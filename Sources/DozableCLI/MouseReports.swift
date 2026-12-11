import Foundation

/// 825: a mouse report a terminal sends while mouse reporting is on (`?1000`/`?1002`/`?1003`), in any of its encodings:
/// SGR (`?1006`: `ESC [ < b ; x ; y M|m`), urxvt (`?1015`: `ESC [ b ; x ; y M`), UTF-8 (`?1005`: `ESC [ M` and three
/// UTF-8 characters) or X10 (`ESC [ M` and three bytes). Pure (`MouseReportTests`).
struct MouseReport: Equatable, Sendable {
    /// The report's bytes, exactly as they came (a report not ours is forwarded as these).
    var raw: [UInt8]
    /// The button code, without X10's offset of 32: the button in its low 2 bits, +4 shift, +8 meta, +16 control,
    /// +32 motion, +64 wheel.
    var code: Int
    /// 1-based column and row.
    var col: Int
    var row: Int
    /// A release (SGR `m`; X10, UTF-8 and urxvt: button 3).
    var released: Bool

    var button: Int { code & 3 }
    var motion: Bool { code & 32 != 0 }
    var wheel: Bool { code & 64 != 0 }
    /// A button pressed (not a release, a motion or the wheel).
    var press: Bool { !released && !motion && !wheel }
    var leftPress: Bool { press && button == 0 }
    var wheelUp: Bool { wheel && !motion && button == 0 }
    var wheelDown: Bool { wheel && !motion && button == 1 }
    /// 855: Shift or Option (meta) held — a terminal passes them only where it does not keep the click for itself.
    var shift: Bool { code & 4 != 0 }
    var meta: Bool { code & 8 != 0 }
    var control: Bool { code & 16 != 0 }
}

/// The modes that make a terminal report the mouse (any tracking mode).
enum MouseModes {
    static let tracking: Set<Int> = [1000, 1002, 1003]
    static let encodings: Set<Int> = [1005, 1006, 1015]
    /// Every mouse mode, in the order they are restored.
    static let all = [1000, 1002, 1003, 1005, 1006, 1015]

    static func reporting(_ dec: Set<Int>) -> Bool { !dec.isDisjoint(with: tracking) }

    /// What Dozable turns on while its panel is open: presses, SGR-encoded.
    static let panelOn = "\u{1B}[?1000h\u{1B}[?1006h"

    /// What puts the terminal's mouse modes back to exactly `dec` (the program's) after the panel's: every mode off
    /// first, then the program's on (826: a reset of any tracking mode turns tracking off, so an `l` after an `h`
    /// would undo it).
    static func restore(_ dec: Set<Int>) -> String {
        all.map { "\u{1B}[?\($0)l" }.joined() + all.filter(dec.contains).map { "\u{1B}[?\($0)h" }.joined()
    }

    /// 826: every tracking mode off — written when the program turns tracking off, so a terminal that kept another
    /// tracking mode on (from a repaint or the panel) stops reporting too.
    static let trackingOff = "\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l"
}

/// Finds mouse reports in the keyboard's bytes, holding one cut by the read to the next (never a lone ESC, never
/// `ESC [` alone — a key is never held up). Everything that is not a report passes as it came, in order.
struct MouseScanner: Sendable {
    enum Item: Equatable, Sendable { case bytes([UInt8]), report(MouseReport) }

    /// The coordinates are UTF-8 characters (`?1005`).
    var utf8 = false
    /// urxvt's decimal form is expected (`?1015`).
    var urxvt = false
    private var held: [UInt8] = []

    init(utf8: Bool = false, urxvt: Bool = false) { self.utf8 = utf8; self.urxvt = urxvt }

    /// A report is never longer than this (a longer "report" is not one).
    static let maximumLength = 32

    mutating func feed(_ input: [UInt8]) -> [Item] {
        let buf = held + input
        held = []
        var out: [Item] = []
        var pass: [UInt8] = []
        var i = 0
        func flush() { if !pass.isEmpty { out.append(.bytes(pass)); pass = [] } }
        while i < buf.count {
            guard buf[i] == 0x1B else { pass.append(buf[i]); i += 1; continue }
            switch Self.parse(buf, i, utf8: utf8, urxvt: urxvt) {
            case .report(let r, let n):
                flush(); out.append(.report(r)); i += n
            case .incomplete:
                held = Array(buf[i...]); i = buf.count
            case .notMouse:
                pass.append(buf[i]); i += 1
            }
        }
        flush()
        return out
    }

    /// The bytes held for the next read (a cut report).
    var holding: [UInt8] { held }

    enum Parse: Equatable { case report(MouseReport, Int), incomplete, notMouse }

    static func parse(_ b: [UInt8], _ i: Int, utf8: Bool, urxvt: Bool) -> Parse {
        let n = b.count
        guard i + 2 < n, b[i] == 0x1B, b[i + 1] == UInt8(ascii: "[") else { return .notMouse }
        let c = b[i + 2]
        if c == UInt8(ascii: "<") {
            // SGR: ESC [ < b ; x ; y M|m
            var j = i + 3
            while j < n, j - i < maximumLength, (b[j] >= 0x30 && b[j] <= 0x39) || b[j] == UInt8(ascii: ";") { j += 1 }
            if j == n { return j - i < maximumLength ? .incomplete : .notMouse }
            guard b[j] == UInt8(ascii: "M") || b[j] == UInt8(ascii: "m") else { return .notMouse }
            let f = String(decoding: b[(i + 3)..<j], as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false).compactMap { Int($0) }
            guard f.count == 3 else { return .notMouse }
            return .report(MouseReport(raw: Array(b[i...j]), code: f[0], col: f[1], row: f[2], released: b[j] == UInt8(ascii: "m")), j - i + 1)
        }
        if c == UInt8(ascii: "M") {
            // X10 (three bytes, each +32) or, with ?1005, three UTF-8 characters.
            var j = i + 3
            var v: [Int] = []
            while v.count < 3 {
                guard j < n else { return .incomplete }
                if utf8, b[j] >= 0xC0 {
                    let len = b[j] >= 0xE0 ? 3 : 2
                    guard j + len <= n else { return .incomplete }
                    let s = String(decoding: b[j..<(j + len)], as: UTF8.self).unicodeScalars.first.map { Int($0.value) }
                    guard let s else { return .notMouse }
                    v.append(s); j += len
                } else {
                    v.append(Int(b[j])); j += 1
                }
            }
            guard v.allSatisfy({ $0 >= 32 }) else { return .notMouse }
            let code = v[0] - 32
            return .report(MouseReport(raw: Array(b[i..<j]), code: code, col: v[1] - 32, row: v[2] - 32,
                                       released: code & 3 == 3 && code & 64 == 0), j - i)
        }
        if urxvt, c >= 0x30, c <= 0x39 {
            // urxvt: ESC [ b ; x ; y M (b with X10's offset)
            var j = i + 2
            while j < n, j - i < maximumLength, (b[j] >= 0x30 && b[j] <= 0x39) || b[j] == UInt8(ascii: ";") { j += 1 }
            if j == n { return j - i < maximumLength ? .incomplete : .notMouse }
            guard b[j] == UInt8(ascii: "M") else { return .notMouse }
            let f = String(decoding: b[(i + 2)..<j], as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false).compactMap { Int($0) }
            guard f.count == 3, f[0] >= 32 else { return .notMouse }
            let code = f[0] - 32
            return .report(MouseReport(raw: Array(b[i...j]), code: code, col: f[1], row: f[2], released: code & 3 == 3 && code & 64 == 0), j - i + 1)
        }
        return .notMouse
    }
}

/// 825: what happens to the mouse reports while the frame shows and the program has mouse reporting on: a press on the
/// frame's row (the terminal's last) is Dozable's — swallowed, with every report after it until a release — and a left
/// press is handed on as `press` (855: the attach client decides — the session's name or folder opens the copy choices, or
/// with Option or Shift copies at once; anywhere else opens the menu); everything else goes to the program byte for byte.
struct FrameMouse: Sendable {
    enum Out: Equatable, Sendable { case forward([UInt8]), press(MouseReport) }

    /// Swallowing the reports of a press on the frame's row until its release.
    private(set) var swallowing = false

    /// `firstFrameRow`: the frame's top row when it is more than one (840: the neutral theme's border line) — a press on
    /// any of its rows is Dozable's.
    mutating func handle(_ items: [MouseScanner.Item], frameRow: Int, firstFrameRow: Int? = nil) -> [Out] {
        let frameRows = min(firstFrameRow ?? frameRow, frameRow)...frameRow
        var out: [Out] = []
        for item in items {
            switch item {
            case .bytes(let b):
                out.append(.forward(b))
            case .report(let r):
                if swallowing {
                    if r.released || (!r.motion && !r.wheel && r.button == 3) { swallowing = false }
                    continue
                }
                if frameRows.contains(r.row), !r.motion, !r.released {
                    // A press (or the wheel) on the frame's row: Dozable's. A wheel has no release.
                    if !r.wheel { swallowing = true }
                    if r.leftPress { out.append(.press(r)) }
                    continue
                }
                out.append(.forward(r.raw))
            }
        }
        // Adjacent forwards joined (the program gets what it would have, in order).
        var joined: [Out] = []
        for o in out {
            if case .forward(let b) = o, case .forward(let a)? = joined.last { joined[joined.count - 1] = .forward(a + b) } else { joined.append(o) }
        }
        return joined
    }
}
