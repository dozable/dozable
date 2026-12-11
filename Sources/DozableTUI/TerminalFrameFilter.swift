// 823 (owner: "reserve lines in the client terminal and report fewer available lines to the running program"): the
// terminal frame — ONE row at the bottom of the person's terminal that `doz attach` keeps for itself while the session's
// program is told it has one row fewer. This is the pure half: a filter over the program's bytes (as they come from the
// daemon, before they reach the terminal) that keeps the program out of that row and draws the row again whenever the
// program's own bytes wiped it. `AttachClient` owns the terminal, the timing and the cursor-position fallback.
// 840: the frame may be TWO rows (the neutral theme's border line above its info row, on a terminal of 20 rows or more):
// `reserved` rows at the bottom, the program told `rows − reserved`. Below, "rows − 1" reads "rows − reserved".
//
// The rules (each pinned by `TerminalFrameTests`):
//   · The scroll region (DECSTBM) is the top `rows − 1` rows. A program's own `CSI t;b r` keeps its top and has its
//     bottom clamped to `rows − 1` (a missing or zero bottom means `rows − 1`); a bare `CSI r` becomes `CSI 1;rows−1 r`.
//     RIS (`ESC c`), DECSTR (`CSI ! p`) and DECALN (`ESC # 8`) reset the terminal's region — it is set again right after.
//   · A cursor address past the program's last row (CUP/HVP `CSI r;c H|f`, VPA `CSI r d`, outside origin mode) is
//     clamped to `rows − 1`: a session larger than this terminal (a watcher's) never writes over the frame.
//   · What clears or re-lays the screen — every ED (`CSI J`, `CSI 0J`, `1J`, `2J`, `3J`, and the `CSI ?…J` forms: ED is
//     not bounded by the scroll region, so a shell prompt's `CSI J` wipes the frame), RIS, DECALN, an alternate-screen
//     switch (`CSI ?1049h|l`, `?1047`, `?47`) — marks the frame "dirty".
//   · A dirty frame is drawn ONCE, at the END of the bytes fed (`feed(_:draw:)` — the client coalesces further, at most
//     once per 50 ms, by feeding with `draw: false` and calling `flush()` later), and never inside a sequence or a UTF-8
//     character cut by the read. How it gets back to where the program's cursor was:
//       – the cursor position is KNOWN (after an absolute placement — CUP/HVP, DECSTBM, RIS, DECALN, DECOM — and nothing
//         since that moves it): a plain CUP back, the program's SGR replayed;
//       – not known, and the program has no saved cursor of its own in use (no DECSC/SCOSC/`?1049h` waiting for its
//         restore): DECSC … DECRC around the draw — the slot is free, and DECRC restores position, SGR, origin mode
//         and character sets exactly;
//       – not known and the slot is the program's (`needsCursor`): the client asks the terminal (DSR 6, `CSI 6n`), holds
//         the program's bytes until the reply and calls `draw(atReportedRow:col:)`; with no reply it sets
//         `saveRestoreFallback` (a frame drawn beats a perfect saved cursor) and flushes.
//   · The state a draw has to step around is tracked from the program's own bytes: its SGR (every SGR since the last
//     reset, replayed after the frame; DECSC/DECRC and SCOSC/SCORC save and restore it), origin mode (DECOM — the frame
//     row is outside the region, so it is switched off around the draw), insert mode (IRM), the G0 character set and
//     shift-out (a program in the DEC line-drawing set must not turn the frame's letters into lines).
//   · Everything else passes byte for byte: ordinary output, OSC/DCS/APC strings, every sequence the filter does not
//     rewrite. A sequence cut by a read is held until it is whole (`feed` carries it), so the result never depends on
//     where the reads were cut.
import Foundation

public struct TerminalFrameFilter: Sendable {
    /// The person's terminal's rows (the frame is the last `reserved`; the program has `rows − reserved`).
    public private(set) var rows: Int
    /// 840: how many rows the frame keeps at the bottom (1, or 2 for a border line above the info row).
    public private(set) var reserved: Int
    /// The frame's rows as bytes, top to bottom, each already fitted to the width and painted (no newline). Set them,
    /// then `markDirty()`. A missing row is drawn blank.
    public var lines: [[UInt8]]
    /// The frame's bottom row (its info row). Setting it keeps any row above.
    public var line: [UInt8] {
        get { lines.last ?? [] }
        set { if lines.isEmpty { lines = [newValue] } else { lines[lines.count - 1] = newValue } }
    }
    /// The program's last row.
    public var last: Int { rows - reserved }
    /// The frame needs drawing, the cursor is not known and DECSC/DECRC is the program's: the client asks the terminal
    /// (DSR 6).
    public var needsCursor: Bool { dirty && cursor == nil && programSaved && !saveRestoreFallback }
    /// 859: the frame can be drawn NOW without asking the terminal anything — between sequences and characters, with the
    /// cursor known or the saved-cursor slot free (or the fallback). The attention blink draws only then: it never sends a
    /// DSR and never holds the program's output.
    public var drawsWithoutAsking: Bool {
        state == .ground && utf8Due == 0 && (cursor != nil || !programSaved || saveRestoreFallback)
    }
    /// The terminal did not answer a cursor question: DECSC/DECRC even while the program's saved cursor is in use.
    public var saveRestoreFallback = false
    /// How many times the frame was drawn (the client's coalescing reads it).
    public private(set) var draws = 0
    /// The frame needs drawing.
    public private(set) var dirty = false
    /// How many cursor-position requests (`CSI 6n`) the PROGRAM sent since the client last took the count — their
    /// replies are the program's and must reach it (the client's own request is answered after them, in order).
    public private(set) var programCursorQueries = 0

    struct Cursor: Equatable, Sendable { var row: Int; var col: Int }

    private enum State: Sendable { case ground, esc, escIntermediate, csi, string, stringEsc }
    private var state: State = .ground
    /// The sequence held so far (a CSI or ESC sequence is only passed on whole).
    private var held: [UInt8] = []
    /// Where the terminal's cursor is, absolute and 1-based (nil: not known).
    private(set) var cursor: Cursor?
    private var saved: Cursor?
    private var sgr: [[UInt8]] = []
    private var savedSGR: [[UInt8]] = []
    private var originMode = false
    private var insertMode = false
    private var regionTop = 1
    private var regionBottom: Int
    private var g0: UInt8 = UInt8(ascii: "B")
    private var shiftedOut = false
    /// The program saved the cursor (DECSC, SCOSC, `?1049h`) and has not restored it since: the slot is in use.
    private(set) var programSaved = false
    /// Continuation bytes still due for the UTF-8 character being printed (no draw in the middle of one).
    private var utf8Due = 0

    /// The most SGR sequences replayed after a draw (since the last reset). Past it the oldest after the first go.
    static let maximumSGR = 32
    /// A CSI longer than this is not one the filter reads: passed on as it is.
    static let maximumSequence = 256

    public init(rows: Int, line: [UInt8] = []) {
        self.init(rows: rows, reserved: 1, lines: [line])
    }

    /// 840: a frame of `reserved` rows (1 or 2), `lines` top to bottom.
    public init(rows: Int, reserved: Int, lines: [[UInt8]] = []) {
        let r = max(1, min(2, reserved))
        self.reserved = r
        self.rows = max(r + 1, rows)
        self.lines = lines
        regionBottom = max(1, self.rows - r)
    }

    // MARK: the client's calls

    /// The program's next bytes → what goes to the terminal (a cut sequence is held for the next call); a dirty frame
    /// drawn after them when `draw` (else it waits for `flush()`).
    public mutating func feed(_ input: [UInt8], draw: Bool = true) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(input.count + 16)
        for b in input { step(b, &out) }
        if draw { out += flush() }
        return out
    }

    /// A dirty frame drawn now, when it can be: not inside a sequence or a character, and either the cursor is known or
    /// DECSC/DECRC is free (or the fallback). Otherwise nothing (`needsCursor` says whether the client should ask).
    public mutating func flush() -> [UInt8] {
        guard dirty, state == .ground, utf8Due == 0 else { return [] }
        if cursor != nil { return draw() }
        if !programSaved || saveRestoreFallback { return drawSaving() }
        return []
    }

    /// Take the count of the program's cursor-position requests seen since the last call.
    public mutating func takeProgramCursorQueries() -> Int {
        defer { programCursorQueries = 0 }
        return programCursorQueries
    }

    /// The frame must be drawn again (its line changed, the mode switched): the bytes that draw it now when the cursor
    /// is known, else nothing (and `needsCursor`).
    public mutating func markDirty() -> [UInt8] {
        dirty = true
        return flush()
    }

    /// The terminal is now `rows` high: the region set again (DECSTBM homes the cursor, so its position is known) and the
    /// frame drawn at the new last row.
    public mutating func resized(rows newRows: Int, reserved newReserved: Int? = nil) -> [UInt8] {
        if let n = newReserved { reserved = max(1, min(2, n)) }
        rows = max(reserved + 1, newRows)
        var out = regionBytes()
        resetRegion()
        cursor = Cursor(row: 1, col: 1)
        dirty = true
        out += flush()
        return out
    }

    /// The terminal answered the cursor-position request (`CSI row;col R` — relative to the region's top in origin mode):
    /// the frame drawn, the cursor put back there. Nothing when the frame is not dirty or a sequence is half read.
    public mutating func draw(atReportedRow row: Int, col: Int) -> [UInt8] {
        guard dirty, state == .ground, utf8Due == 0 else { return [] }
        cursor = Cursor(row: originMode ? row + regionTop - 1 : row, col: col)
        return draw()
    }

    /// The bytes that give the terminal its whole screen back and clear the frame's row, for every way out — the
    /// cursor stays where the program left it (DECSC/DECRC: the program is gone from this terminal by then).
    public static func restore(rows: Int, reserved: Int = 1) -> [UInt8] {
        let top = max(1, rows - max(1, reserved) + 1)
        let clears = (top...max(top, rows)).map { "\u{1B}[\($0);1H\u{1B}[2K" }.joined()
        return Array(("\u{1B}7\u{1B}[r" + clears + "\u{1B}8").utf8)
    }

    /// 840: the bytes that draw the frame's rows at the bottom of a `rows`-high terminal, cursor and attributes saved and
    /// restored around them (DECSC/DECRC) — for a frame drawn while the program's bytes are not flowing (the not-running
    /// panel shows).
    public static func drawRows(_ lines: [[UInt8]], rows: Int) -> [UInt8] {
        var out = Array("\u{1B}7".utf8)
        for (i, l) in lines.enumerated() { out += row(rows - lines.count + 1 + i, l) }
        return out + Array("\u{1B}8".utf8)
    }

    /// 843: one frame row drawn OVER the old one from column 1, then the rest of the line erased — never erased first
    /// (an erase-then-write shows a blank row for a moment: each redraw of the frame flickered in a real terminal, the
    /// owner's "flickers wildly"; 840 made the not-running panel's rows the same). A row that fills itself to the edge
    /// (a bar theme's `ESC[K` under its colour) is not erased again.
    static let rowEnd = Array("\u{1B}[0m\u{1B}[K".utf8)
    static func row(_ n: Int, _ line: [UInt8]) -> [UInt8] {
        let filled = line.count >= 6 && Array(line.suffix(7)) == Array("\u{1B}[K\u{1B}[0m".utf8)
        return Array("\u{1B}[\(n);1H\u{1B}[0m".utf8) + line + (filled ? Array("\u{1B}[0m".utf8) : rowEnd)
    }

    /// The frame's rows' bytes: each drawn over the old one from column 1 of its row (`row`).
    private func frameBytes() -> [UInt8] {
        var out: [UInt8] = []
        for i in 0..<reserved {
            let l = i < reserved - lines.count ? [] : lines[i - (reserved - lines.count)]
            out += Self.row(rows - reserved + 1 + i, l)
        }
        return out
    }

    /// The scroll region this filter keeps: the top `rows − reserved` rows.
    public func regionBytes() -> [UInt8] { Array("\u{1B}[1;\(last)r".utf8) }

    // MARK: the parser

    private mutating func step(_ b: UInt8, _ out: inout [UInt8]) {
        switch state {
        case .ground:
            switch b {
            case 0x1B:
                held = [b]
                state = .esc
                utf8Due = 0
            case 0x0E:
                shiftedOut = true
                out.append(b)
            case 0x0F:
                shiftedOut = false
                out.append(b)
            case 0x00, 0x07, 0x7F:
                out.append(b)                                     // NUL, BEL, DEL: the cursor stays
            default:
                out.append(b)
                cursor = nil                                      // printed, or a control that moves it
                switch b {
                case 0x80...0xBF: utf8Due = max(0, utf8Due - 1)
                case 0xC0...0xDF: utf8Due = 1
                case 0xE0...0xEF: utf8Due = 2
                case 0xF0...0xF7: utf8Due = 3
                default: utf8Due = 0
                }
            }
        case .esc:
            switch b {
            case UInt8(ascii: "["):
                held.append(b)
                state = .csi
            case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"):
                out += held + [b]                                 // a string: passed on as it comes
                held = []
                state = .string
            case 0x20...0x2F:
                held.append(b)
                state = .escIntermediate
            case 0x1B:
                out += held                                       // ESC ESC: the first one alone
                held = [b]
            case 0x18, 0x1A:
                out += held + [b]                                 // CAN / SUB: cancelled
                held = []
                state = .ground
            default:
                out += held + [b]
                held = []
                state = .ground
                escFinal(b, &out)
            }
        case .escIntermediate:
            if b == 0x18 || b == 0x1A {
                out += held + [b]; held = []; state = .ground
            } else if (0x20...0x2F).contains(b), held.count < 8 {
                held.append(b)
            } else {
                let seq = held + [b]
                out += seq
                held = []
                state = .ground
                if seq.count == 3, seq[1] == UInt8(ascii: "(") { g0 = b }
                if seq.count == 3, seq[1] == UInt8(ascii: "#"), b == UInt8(ascii: "8") {
                    // DECALN: the screen filled with E's, the margins reset, the cursor home.
                    out += regionBytes()
                    resetRegion()
                    cursor = Cursor(row: 1, col: 1)
                    dirty = true
                }
            }
        case .csi:
            if b == 0x1B {
                out += held                                       // an ESC inside a CSI starts a new sequence
                held = [b]
                state = .esc
            } else if b == 0x18 || b == 0x1A {
                out += held + [b]; held = []; state = .ground
            } else {
                held.append(b)
                if (0x40...0x7E).contains(b) {
                    let seq = held
                    held = []
                    state = .ground
                    csi(seq, &out)
                } else if held.count > Self.maximumSequence {
                    out += held; held = []; state = .ground; cursor = nil
                }
            }
        case .string:
            if b == 0x1B {
                state = .stringEsc
            } else {
                out.append(b)
                if b == 0x07 || b == 0x18 || b == 0x1A { state = .ground }
            }
        case .stringEsc:
            if b == UInt8(ascii: "\\") {
                out += [0x1B, b]
                state = .ground
            } else {
                // ESC ends the string and begins the next sequence.
                held = [0x1B]
                state = .esc
                step(b, &out)
            }
        }
    }

    /// `ESC` + a final byte.
    private mutating func escFinal(_ b: UInt8, _ out: inout [UInt8]) {
        switch b {
        case UInt8(ascii: "c"):
            // RIS: everything reset, the screen cleared, the cursor home.
            resetAll()
            out += regionBytes()
            cursor = Cursor(row: 1, col: 1)
            dirty = true
        case UInt8(ascii: "7"):
            saved = cursor
            savedSGR = sgr
            programSaved = true
        case UInt8(ascii: "8"):
            cursor = saved
            sgr = savedSGR
            programSaved = false
        case UInt8(ascii: "="), UInt8(ascii: ">"):
            break                                                 // keypad modes
        default:
            cursor = nil                                          // IND, NEL, RI and the rest: assume it moved
        }
    }

    /// One whole CSI sequence (`held`, from ESC to its final byte): what goes out, and what it does to the state.
    private mutating func csi(_ seq: [UInt8], _ out: inout [UInt8]) {
        let final = seq[seq.count - 1]
        var i = 2
        var prefix: UInt8?
        if i < seq.count - 1, (0x3C...0x3F).contains(seq[i]) { prefix = seq[i]; i += 1 }
        var paramBytes: [UInt8] = []
        while i < seq.count - 1, (0x30...0x3F).contains(seq[i]) { paramBytes.append(seq[i]); i += 1 }
        var inter: [UInt8] = []
        while i < seq.count - 1, (0x20...0x2F).contains(seq[i]) { inter.append(seq[i]); i += 1 }
        let malformed = i != seq.count - 1
        let params: [Int?] = paramBytes.isEmpty ? [] : String(decoding: paramBytes, as: UTF8.self)
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? nil : Int($0.split(separator: ":").first.map(String.init) ?? "") }
        func p(_ k: Int, _ d: Int) -> Int { k < params.count ? (params[k].map { $0 == 0 ? d : $0 } ?? d) : d }
        let plain = prefix == nil && inter.isEmpty && !malformed

        switch final {
        case UInt8(ascii: "r") where plain:
            // DECSTBM: the program's top kept, its bottom never past the program's last row.
            let top = p(0, 1)
            let bottom = min(p(1, last), last)
            out += Array("\u{1B}[\(top);\(bottom)r".utf8)
            if top < bottom {
                regionTop = top
                regionBottom = bottom
                cursor = Cursor(row: originMode ? top : 1, col: 1)
            }
        case UInt8(ascii: "H"), UInt8(ascii: "f"):
            guard plain else { out += seq; cursor = nil; return }
            let r = p(0, 1), c = p(1, 1)
            if originMode {
                out += seq
                cursor = Cursor(row: min(regionTop + r - 1, regionBottom), col: c)
            } else if r > last {
                out += Array("\u{1B}[\(last);\(c)\(String(UnicodeScalar(final)))".utf8)
                cursor = Cursor(row: last, col: c)
            } else {
                out += seq
                cursor = Cursor(row: r, col: c)
            }
        case UInt8(ascii: "d") where plain:
            // VPA: the row only (the column is not known).
            if !originMode, p(0, 1) > last { out += Array("\u{1B}[\(last)d".utf8) } else { out += seq }
            cursor = nil
        case UInt8(ascii: "J") where (prefix == nil || prefix == UInt8(ascii: "?")) && inter.isEmpty && !malformed:
            out += seq
            // Every ED: 0 (from the cursor down — the frame's row too: a shell's prompt), 2 (all), 3 (the scrollback; some
            // terminals the screen too), and 1 as well (cheap, and a terminal whose region was lost would reach the row).
            dirty = true
        case UInt8(ascii: "h"), UInt8(ascii: "l"):
            out += seq
            guard inter.isEmpty, !malformed else { return }
            let on = final == UInt8(ascii: "h")
            if prefix == UInt8(ascii: "?") {
                for m in params.compactMap({ $0 }) {
                    switch m {
                    case 1049:
                        // The alternate screen with the cursor saved (as DECSC) and restored.
                        if on { saved = cursor; savedSGR = sgr } else { cursor = saved; sgr = savedSGR }
                        programSaved = on
                        dirty = true
                    case 1047, 47:
                        dirty = true
                    case 6:
                        originMode = on
                        cursor = Cursor(row: on ? regionTop : 1, col: 1)  // DECOM homes the cursor
                    default:
                        break
                    }
                }
                } else if prefix == nil, params.contains(where: { $0 == 4 }) {
                insertMode = on
            }
        case UInt8(ascii: "p") where prefix == nil && inter == [UInt8(ascii: "!")] && !malformed:
            // DECSTR: a soft reset — the margins full, origin and insert off, SGR and character sets reset, the saved
            // cursor home. The cursor itself stays: the region is set again around it.
            out += seq
            originMode = false
            insertMode = false
            sgr = []
            savedSGR = []
            g0 = UInt8(ascii: "B")
            shiftedOut = false
            programSaved = false
            resetRegion()
            if let c = cursor {
                out += regionBytes() + Array("\u{1B}[\(c.row);\(c.col)H".utf8)
                saved = Cursor(row: 1, col: 1)
            } else {
                // Not known: DECSC/DECRC around it. DECSTR has just reset the saved cursor, so nothing of the program's
                // own is lost — the saved position becomes this one instead of home (said in sessions.md).
                out += [0x1B, UInt8(ascii: "7")] + regionBytes() + [0x1B, UInt8(ascii: "8")]
                saved = nil
            }
        case UInt8(ascii: "n") where plain:
            out += seq
            if params.count == 1, params[0] == 6 { programCursorQueries += 1 }
        case UInt8(ascii: "s") where plain && params.isEmpty:
            out += seq                                            // SCOSC: as DECSC
            saved = cursor
            savedSGR = sgr
            programSaved = true
        case UInt8(ascii: "u") where plain && params.isEmpty:
            out += seq                                            // SCORC: as DECRC
            cursor = saved
            sgr = savedSGR
            programSaved = false
        case UInt8(ascii: "m") where plain:
            out += seq
            let reset = params.isEmpty || params[0] == nil || params[0] == 0
            if reset { sgr = [seq] } else {
                sgr.append(seq)
                if sgr.count > Self.maximumSGR { sgr.remove(at: 1) }
            }
        case UInt8(ascii: "J"), UInt8(ascii: "K"), UInt8(ascii: "m"), UInt8(ascii: "n"), UInt8(ascii: "c"), UInt8(ascii: "t"),
             UInt8(ascii: "q"), UInt8(ascii: "p"), UInt8(ascii: "u"), UInt8(ascii: "@"), UInt8(ascii: "P"), UInt8(ascii: "X"),
             UInt8(ascii: "S"), UInt8(ascii: "T"), UInt8(ascii: "y"), UInt8(ascii: "x"), UInt8(ascii: "s"), UInt8(ascii: "g"):
            out += seq                                            // the cursor stays (the forms not read above too)
        default:
            out += seq
            cursor = nil                                          // a move, or a sequence not known: assume it moved
        }
    }

    private mutating func resetRegion() {
        regionTop = 1
        regionBottom = last
    }

    private mutating func resetAll() {
        sgr = []
        savedSGR = []
        saved = nil
        programSaved = false
        originMode = false
        insertMode = false
        g0 = UInt8(ascii: "B")
        shiftedOut = false
        resetRegion()
    }

    /// 859: ONE cell of the info row (the terminal's last) redrawn — `cell` is its style and character, `col` 1-based — the
    /// cursor and every piece of state put back exactly as a whole draw does. nil when it cannot be done without asking the
    /// terminal (`drawsWithoutAsking` false) or while the frame is dirty (a whole draw is due — it draws the cell too). The
    /// working spinner's step: a few dozen bytes, never a DSR, never the program's output held. `lines` is the caller's to
    /// keep current (a later whole draw shows the same).
    public mutating func patch(col: Int, cell: [UInt8]) -> [UInt8]? {
        guard drawsWithoutAsking, !dirty, col >= 1 else { return nil }
        let inner = Array("\u{1B}[\(rows);\(col)H".utf8) + cell + Array("\u{1B}[0m".utf8)
        return cursor != nil ? wrapKnown(inner) : wrapSaving(inner)
    }

    /// The frame drawn at the last row, the cursor and every piece of state put back. Needs a known cursor.
    private mutating func draw() -> [UInt8] {
        guard cursor != nil else { return [] }
        let out = wrapKnown(frameBytes())
        dirty = false
        draws += 1
        return out
    }

    /// `inner` written with the cursor known: the modes that change what is drawn off, then put back with the cursor and the
    /// program's SGR.
    private func wrapKnown(_ inner: [UInt8]) -> [UInt8] {
        guard let c = cursor else { return [] }
        var s = ""
        if originMode { s += "\u{1B}[?6l" }
        if insertMode { s += "\u{1B}[4l" }
        if shiftedOut { s += "\u{0F}" }
        if g0 != UInt8(ascii: "B") { s += "\u{1B}(B" }
        var out = Array(s.utf8) + inner
        s = "\u{1B}[0m"
        if g0 != UInt8(ascii: "B") { s += "\u{1B}(" + String(UnicodeScalar(g0)) }
        if shiftedOut { s += "\u{0E}" }
        if insertMode { s += "\u{1B}[4h" }
        if originMode { s += "\u{1B}[?6h\u{1B}[\(c.row - regionTop + 1);\(c.col)H" } else { s += "\u{1B}[\(c.row);\(c.col)H" }
        out += Array(s.utf8)
        for g in sgr { out += g }
        return out
    }

    /// The frame drawn with the cursor not known: DECSC … DECRC around it (the program's own slot is free, or the
    /// terminal would not say where the cursor is). DECRC restores the position, SGR, origin mode and character sets;
    /// insert mode is not saved, so it is put back by hand.
    private mutating func drawSaving() -> [UInt8] {
        let out = wrapSaving(frameBytes())
        dirty = false
        draws += 1
        return out
    }

    /// `inner` written with the cursor not known: DECSC … DECRC around it.
    private func wrapSaving(_ inner: [UInt8]) -> [UInt8] {
        var s = "\u{1B}7"
        if originMode { s += "\u{1B}[?6l" }
        if insertMode { s += "\u{1B}[4l" }
        if shiftedOut { s += "\u{0F}" }
        if g0 != UInt8(ascii: "B") { s += "\u{1B}(B" }
        var out = Array(s.utf8) + inner
        s = "\u{1B}[0m"
        if insertMode { s += "\u{1B}[4h" }
        s += "\u{1B}8"
        out += Array(s.utf8)
        return out
    }
}

/// 823: the terminal's answers to the client's own cursor-position request, taken out of what the person types.
/// The program's requests are answered first (a terminal answers in order), so the client says how many replies in a
/// row are the program's (`programFirst`) before its own; only `CSI row;col R` is read, and only while one of the
/// client's own is outstanding (`expecting`) — otherwise every byte passes.
public struct CursorReplyTaker: Sendable {
    private var carry: [UInt8] = []
    public init() {}

    /// What was typed → (what goes on to the program, the replies taken). `ours`: called for each reply in order —
    /// true when it is the client's (taken), false when it is the program's (passed on).
    public mutating func feed(_ bytes: [UInt8], expecting: Bool, ours: (Int, Int) -> Bool) -> (pass: [UInt8], taken: [(row: Int, col: Int)]) {
        guard expecting || !carry.isEmpty else { return (bytes, []) }
        let b = carry + bytes
        carry = []
        var pass: [UInt8] = []
        var taken: [(row: Int, col: Int)] = []
        var i = 0
        while i < b.count {
            guard b[i] == 0x1B else { pass.append(b[i]); i += 1; continue }
            // ESC [ digits ; digits R
            var j = i + 1
            // A lone ESC at the end is a key (Esc), never held: a terminal writes its reply in one piece.
            if j >= b.count { pass += b[i...]; break }
            guard b[j] == UInt8(ascii: "[") else { pass.append(b[i]); i += 1; continue }
            j += 1
            var nums: [Int] = [0]
            var digits = 0
            var complete = false
            var bad = false
            while j < b.count {
                let c = b[j]
                if (0x30...0x39).contains(c) { nums[nums.count - 1] = nums[nums.count - 1] * 10 + Int(c - 0x30); digits += 1; if digits > 6 { bad = true; break } }
                else if c == UInt8(ascii: ";"), nums.count == 1 { nums.append(0); digits = 0 }
                else if c == UInt8(ascii: "R"), nums.count == 2 { complete = true; break }
                else { bad = true; break }
                j += 1
            }
            if bad { pass.append(b[i]); i += 1; continue }
            if !complete {
                if expecting, b.count - i <= 16 { carry = Array(b[i...]) } else { pass += b[i...] }
                break
            }
            if ours(nums[0], nums[1]) { taken.append((nums[0], nums[1])) } else { pass += b[i...j] }
            i = j + 1
        }
        return (pass, taken)
    }

    /// Whatever is held (the client stopped expecting): passed on.
    public mutating func flush() -> [UInt8] {
        defer { carry = [] }
        return carry
    }
}
