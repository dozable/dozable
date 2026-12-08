import Foundation

/// 820 — the not-running panel's wordmark, drawn and erased in many "pixel" styles (the owner, 2026-12-08: "create 7
/// more animation styles that are 'pixel' based for the word mark draw and erase including: horizontal scan, slide each
/// letter in and out, slide the rows in from alternate sides of the screen, stop in the middle for some 'pong', stop a
/// bit later for some sine wave drawing; get creative. try some inverse variations").
///
/// The banner is a grid of cells — three rows, each exactly as wide as the still banner's row (the left hatch, a space, the
/// wordmark, a space, the right hatch stepping down) — and every style is a pure function of the time to that grid. So a
/// style can use the hatch (pong's court, the sine wave, letters arriving from the edge) yet never changes the banner's
/// size: the frame and the text below are never touched, and the panel's height is fixed. Each cycle: draw, hold, erase,
/// rest — one style per cycle, in rotation, at random, or one chosen (`ui.wordmark_animation`).
enum WordmarkStyle: String, CaseIterable, Sendable {
    case grow, scan, letters, rows, pong, sine, rain, typewriter
    case growInverse = "grow-inverse", scanInverse = "scan-inverse", rowsInverse = "rows-inverse"

    var inverse: Bool { self == .growInverse || self == .scanInverse || self == .rowsInverse }
    /// The style an inverse one cuts out.
    var base: WordmarkStyle {
        switch self {
        case .growInverse: .grow
        case .scanInverse: .scan
        case .rowsInverse: .rows
        default: self
        }
    }
}

enum BannerCell: Equatable, Sendable {
    case blank
    case hatch
    /// A pixel of the wordmark: its glyph and its column in the wordmark (its colour in the gradient).
    case mark(Character, Int)
    /// A bright cell of a style's own (the scan line, a cursor, a raindrop, the ball and paddles, the wave).
    case accent(Character)
    /// A solid cell: the inverse styles' background, the word cut out of it.
    case solid
}

enum WordmarkAnimation {
    /// One cycle (seconds): draw, hold, erase, rest — 819's grow-and-dissolve rhythm.
    static let draw = NotRunningPanel.grow, hold = NotRunningPanel.hold, erase = NotRunningPanel.dissolve, rest = NotRunningPanel.rest
    static var period: Double { draw + hold + erase + rest }

    /// The rotation: the original first, the owner's five, two more, then the inverse variations.
    static let rotation: [WordmarkStyle] = [.grow, .scan, .letters, .rows, .pong, .sine, .rain, .typewriter,
                                            .growInverse, .scanInverse, .rowsInverse]
    static let settingChoices = ["rotate", "random"] + WordmarkStyle.allCases.map(\.rawValue)

    /// The style of cycle `n` for the setting (`rotate`, `random`, or a style's name).
    static func style(cycle n: Int, setting: String) -> WordmarkStyle {
        if let one = WordmarkStyle(rawValue: setting) { return one }
        if setting == "random" {
            var x = UInt64(truncatingIfNeeded: n) &* 0x9E37_79B9_7F4A_7C15
            x ^= x >> 29
            return rotation[Int(x % UInt64(rotation.count))]
        }
        return rotation[((n % rotation.count) + rotation.count) % rotation.count]
    }

    // MARK: the grid

    static let left = 4
    static var markWidth: Int { NotRunningPanel.wordmark[0].count }
    static var markX: Int { left + 1 }
    static var fieldX: Int { left + 1 + markWidth + 1 }
    /// Row `r`'s width for a banner `width` wide (the right hatch steps down a cell a row).
    static func rowWidth(_ r: Int, width: Int) -> Int { fieldX + max(0, width - left - markWidth - 2 - r) }

    static func markChar(_ r: Int, _ c: Int) -> Character { Array(NotRunningPanel.wordmark[r])[c] }

    /// The still banner's row: hatch, a space, the wordmark, a space, hatch.
    static func base(_ r: Int, width: Int, mark: Bool = true) -> [BannerCell] {
        var row = [BannerCell](repeating: .blank, count: rowWidth(r, width: width))
        for x in 0..<left { row[x] = .hatch }
        for x in fieldX..<row.count { row[x] = .hatch }
        if mark { for c in 0..<markWidth where markChar(r, c) != " " { row[markX + c] = .mark(markChar(r, c), c) } }
        return row
    }

    static func ease(_ p: Double) -> Double { let q = min(1, max(0, p)); return q * q * (3 - 2 * q) }

    /// The three rows at `t` seconds into the animation (the cycle's style for `setting`).
    static func frame(at t: Double, width: Int, setting: String = "rotate") -> [[BannerCell]] {
        let n = Int((t / period).rounded(.down))
        let s = t - Double(n) * period
        let style = style(cycle: n, setting: setting)
        var rows = (0..<3).map { cells(style.base, row: $0, s: s, width: width) }
        if style.inverse { rows = rows.map(invert) }
        return rows
    }

    /// Inverse: the background solid, the word's pixels cut out of it (a style's own accents stay).
    static func invert(_ row: [BannerCell]) -> [BannerCell] {
        row.map { cell in
            switch cell {
            case .mark: .blank
            case .blank, .hatch, .solid: .solid
            case .accent: cell
            }
        }
    }

    // MARK: the styles

    static func cells(_ style: WordmarkStyle, row r: Int, s: Double, width: Int) -> [BannerCell] {
        let drawing = s < draw, holding = s >= draw && s < draw + hold, erasing = s >= draw + hold && s < draw + hold + erase
        let p = drawing ? s / draw : erasing ? (s - draw - hold) / erase : 0
        let h = s - draw                                         // seconds into the hold
        switch style {
        case .grow, .growInverse:
            var row = base(r, width: width, mark: false)
            for c in 0..<markWidth where markChar(r, c) != " " && NotRunningPanel.stands(r, c, at: s) { row[markX + c] = .mark(markChar(r, c), c) }
            return row

        case .scan, .scanInverse:
            // A line sweeps across: drawing what it has passed, then erasing it.
            guard drawing || erasing else { return holding ? base(r, width: width) : base(r, width: width, mark: false) }
            var row = base(r, width: width, mark: false)
            let x = p * Double(markWidth + 1) - 1
            for c in 0..<markWidth where markChar(r, c) != " " {
                let passed = Double(c) < x
                if drawing ? passed : !passed { row[markX + c] = .mark(markChar(r, c), c) }
            }
            let line = Int(x.rounded(.down))
            if (0..<markWidth).contains(line) { row[markX + line] = .accent("▐") }
            return row

        case .letters:
            // Each letter slides in from the right edge, one after another; out to the left to erase.
            guard drawing || erasing else { return holding ? base(r, width: width) : base(r, width: width, mark: false) }
            var row = base(r, width: width, mark: false)
            for k in 0..<7 {
                let q = ease((p - Double(k) * 0.08) / 0.44)
                let home = markX + 5 * k
                let x = drawing ? home + Int(((1 - q) * Double(row.count - home)).rounded())
                                : home - Int((q * Double(home + 4)).rounded())
                if drawing && q <= 0 { continue }
                for j in 0..<4 {
                    let c = 5 * k + j
                    guard c < markWidth, markChar(r, c) != " " else { continue }
                    let at = x + j
                    if at >= 0, at < row.count { row[at] = .mark(markChar(r, c), c) }
                }
            }
            return row

        case .rows, .rowsInverse:
            // The rows slide in from alternate sides and meet; they slide apart to erase.
            guard drawing || erasing else { return holding ? base(r, width: width) : base(r, width: width, mark: false) }
            var row = base(r, width: width, mark: false)
            let fromLeft = r % 2 == 0
            let span = Double(row.count)
            let off = Int(((drawing ? 1 - ease(p) : ease(p)) * span).rounded()) * (fromLeft ? -1 : 1)
            for c in 0..<markWidth where markChar(r, c) != " " {
                let at = markX + c + off
                if at >= 0, at < row.count { row[at] = .mark(markChar(r, c), c) }
            }
            return row

        case .pong:
            // Drawn and erased as it grows; mid-hold, a game of pong in the right hatch.
            var row = cells(.grow, row: r, s: s, width: width)
            let fieldW = rowWidth(2, width: width) - fieldX
            guard holding, h > 0.8, h < hold - 0.8, fieldW >= 8 else { return row }
            for x in fieldX..<row.count { row[x] = .blank }
            let g = h - 0.8
            let ballX = fieldX + 1 + triangle(g * 22, Double(fieldW - 3))
            let ballY = triangle(g * 5, 2)
            if ballY == r { row[ballX] = .accent("●") }
            if r == ballY || r == min(2, ballY + 1) { row[fieldX] = .accent("▐"); row[fieldX + fieldW - 1] = .accent("▌") }
            return row

        case .sine:
            // Drawn as it grows; later in the hold the word ripples and a sine wave runs through the hatch.
            var row = cells(.grow, row: r, s: s, width: width)
            guard holding, h > 1.6, h < hold - 0.4 else { return row }
            let g = h - 1.6
            let shift = Int((1.6 * sin(2 * .pi * g * 0.9 + Double(r) * 1.1)).rounded())
            var moved = base(r, width: width, mark: false)
            for c in 0..<markWidth where markChar(r, c) != " " {
                let at = markX + c + shift
                if at >= 0, at < moved.count { moved[at] = .mark(markChar(r, c), c) }
            }
            for x in fieldX..<moved.count {
                let y = Int((1 + sin(2 * .pi * (Double(x - fieldX) / 14 - g * 0.7))).rounded())
                moved[x] = y == r ? .accent("•") : .blank
            }
            row = moved
            return row

        case .rain:
            // Drops fall in each column and stack into the letters; they drain away to erase.
            guard drawing else { return erasing ? cells(.grow, row: r, s: s, width: width) : holding ? base(r, width: width) : base(r, width: width, mark: false) }
            var row = base(r, width: width, mark: false)
            for c in 0..<markWidth {
                let d = NotRunningPanel.columnDelay(c)
                for k in 0..<3 {                                 // drop k fills row 2 - k
                    let target = 2 - k
                    guard markChar(target, c) != " " else { continue }
                    let fall = (s - d - Double(k) * 0.28) * 14
                    guard fall >= 0 else { continue }
                    if fall >= Double(target) { if r == target { row[markX + c] = .mark(markChar(r, c), c) } }
                    else if Int(fall) == r, case .blank = row[markX + c] { row[markX + c] = .accent("·") }
                }
            }
            return row

        case .typewriter:
            // Letters typed one by one behind a blinking block cursor; backspaced away to erase.
            var row = base(r, width: width, mark: false)
            let shown: Int
            if drawing { shown = min(7, Int(p * 8)) } else if holding { shown = 7 } else if erasing { shown = max(0, 7 - Int(p * 8)) } else { shown = 0 }
            for k in 0..<shown {
                for j in 0..<4 where markChar(r, 5 * k + j) != " " { row[markX + 5 * k + j] = .mark(markChar(r, 5 * k + j), 5 * k + j) }
            }
            let blinkOn = Int((s * 2.5).rounded(.down)) % 2 == 0
            let cursorShows = drawing || erasing || (holding && h < 1.2)
            if cursorShows, blinkOn, r == 1 || r == 2 {
                let x = min(markX + 5 * shown, fieldX - 1)         // after the last letter (the gap after the word, at the end)
                if x < row.count { row[x] = .accent("█") }
            }
            return row

        }
    }

    /// A triangle wave over 0…`span` (integer steps) at position `x`.
    static func triangle(_ x: Double, _ span: Double) -> Int {
        guard span > 0 else { return 0 }
        let m = x.truncatingRemainder(dividingBy: 2 * span)
        return Int((m <= span ? m : 2 * span - m).rounded())
    }
}
