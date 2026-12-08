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
///
/// The owner's review (2026-12-08): the inverse variations went ("they don't look good"); pong lasts longer and is played
/// in the word's own place, each paddle following the ball on its own. Then two more, as homages in our own pixels (no
/// arcade sprite copied): a small visitor drops in, looks around and leaves (`invade`), and a round chomper eats a row of
/// dots, chasing three little ghosts, the word behind it (`chase`). And a starfield: stars stream past at three depths, and
/// the word assembles out of them and dissolves back into the field (`starfield`).
enum WordmarkStyle: String, CaseIterable, Sendable {
    case grow, scan, letters, rows, pong, sine, rain, typewriter, invade, chase, starfield
}

enum BannerCell: Equatable, Sendable {
    case blank
    case hatch
    /// A pixel of the wordmark: its glyph and its column in the wordmark (its colour in the gradient).
    case mark(Character, Int)
    /// A bright cell of a style's own (the scan line, a cursor, a raindrop, the ball and paddles, the wave).
    case accent(Character)
    /// A star of the starfield at its depth (0 far: dim and slow … 2 near: bright and fast).
    case star(Character, Int)
}

enum WordmarkAnimation {
    /// One cycle (seconds): draw, hold, erase, rest — 819's grow-and-dissolve rhythm.
    static let draw = NotRunningPanel.grow, hold = NotRunningPanel.hold, erase = NotRunningPanel.dissolve, rest = NotRunningPanel.rest
    static var period: Double { draw + hold + erase + rest }
    /// Pong's hold is longer: the word stands, steps aside for the game, and comes back.
    static let pongHold = 12.0
    static func holdTime(_ style: WordmarkStyle) -> Double { style == .pong ? pongHold : hold }
    /// The visitor and the chase take longer to draw and erase: they have a story to tell first.
    static func drawTime(_ style: WordmarkStyle) -> Double {
        switch style { case .invade: invadeDraw; case .chase: chaseDraw; case .starfield: starDraw; default: draw }
    }
    static func eraseTime(_ style: WordmarkStyle) -> Double {
        switch style { case .invade: invadeErase; case .chase: chaseErase; case .starfield: starErase; default: erase }
    }
    static func period(of style: WordmarkStyle) -> Double { drawTime(style) + holdTime(style) + eraseTime(style) + rest }

    /// The rotation: the original first, the owner's five, two more, then the visitor, the chase and the starfield.
    static let rotation: [WordmarkStyle] = [.grow, .scan, .letters, .rows, .pong, .sine, .rain, .typewriter, .invade, .chase, .starfield]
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
        let (style, s) = locate(t, setting: setting)
        return (0..<3).map { cells(style, row: $0, s: s, width: width) }
    }

    /// The style at `t` seconds into the animation and the seconds into its cycle (cycles differ in length: pong's is longer).
    static func locate(_ t: Double, setting: String) -> (WordmarkStyle, Double) {
        let t = max(0, t)
        if let one = WordmarkStyle(rawValue: setting) { return (one, t.truncatingRemainder(dividingBy: period(of: one))) }
        if setting == "random" {
            var n = 0, start = 0.0
            while true {
                let style = style(cycle: n, setting: setting), p = period(of: style)
                if t < start + p { return (style, t - start) }
                start += p; n += 1
            }
        }
        var s = t.truncatingRemainder(dividingBy: rotation.map { period(of: $0) }.reduce(0, +))
        for style in rotation {
            if s < period(of: style) { return (style, s) }
            s -= period(of: style)
        }
        return (rotation[0], 0)
    }

    /// Where `style`'s cycle starts in the rotation (tests, a demo).
    static func start(of style: WordmarkStyle) -> Double {
        rotation.prefix { $0 != style }.map { period(of: $0) }.reduce(0, +)
    }

    // MARK: the styles

    static func cells(_ style: WordmarkStyle, row r: Int, s: Double, width: Int) -> [BannerCell] {
        let held = holdTime(style), drawT = drawTime(style), eraseT = eraseTime(style)
        let drawing = s < drawT, holding = s >= drawT && s < drawT + held, erasing = s >= drawT + held && s < drawT + held + eraseT
        let p = drawing ? s / drawT : erasing ? (s - drawT - held) / eraseT : 0
        let h = s - drawT                                        // seconds into the hold
        let e = s - drawT - held                                 // seconds into the erase
        switch style {
        case .grow:
            var row = base(r, width: width, mark: false)
            for c in 0..<markWidth where markChar(r, c) != " " && NotRunningPanel.stands(r, c, at: s) { row[markX + c] = .mark(markChar(r, c), c) }
            return row

        case .scan:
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

        case .rows:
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
            // Grown and dissolved like grow; in its longer hold the word steps aside and a game of pong is played in its
            // own place (its three rows and its width), each paddle following the ball on its own.
            if !holding { return cells(.grow, row: r, s: drawing ? s : s - (held - hold), width: width) }
            guard h > pongIn, h < held - pongOut else { return base(r, width: width) }
            var row = base(r, width: width, mark: false)
            let g = h - pongIn
            let ballX = markX + 1 + triangle(g * 15, Double(markWidth - 3))
            if Int(ballY(g).rounded()) == r { row[ballX] = .accent("●") }
            if (0...1).map({ paddle(g, lag: 0.15, aim: 0.5) + $0 }).contains(r) { row[markX] = .accent("▐") }
            if (0...1).map({ paddle(g, lag: 0.4, aim: 0.2) + $0 }).contains(r) { row[markX + markWidth - 1] = .accent("▌") }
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


        case .invade:
            // A small visitor drops in from above, looks left and right with a shuffle, and leaves the way it came; then
            // the word grows. To erase: the word sinks away, and it drops in again to look at where it stood, and leaves.
            guard drawing || erasing else { return holding ? base(r, width: width) : base(r, width: width, mark: false) }
            let x0 = markX + markWidth / 2 - 2
            let sunk = erase                                                              // erasing: the word goes first
            let t = drawing ? s : e - sunk
            var row: [BannerCell]
            if drawing {
                row = t < invadeWord ? base(r, width: width, mark: false)
                                     : cells(.grow, row: r, s: (t - invadeWord) / (invadeDraw - invadeWord) * draw, width: width)
            } else {
                row = cells(.grow, row: r, s: draw + hold + min(e, sunk), width: width)
            }
            let leaveAt = drawing ? 2.2 : 1.6, gone = leaveAt + 0.6
            guard t >= 0, t < gone else { return row }
            let dy: Int
            if t < 0.5 { dy = Int((-3 + 3 * ease(t / 0.5)).rounded()) }                    // dropping in
            else if t < leaveAt { dy = 0 }
            else { dy = Int((-3 * ease((t - leaveAt) / 0.6)).rounded()) }                    // leaving upwards
            let look = t >= 0.5 && t < leaveAt ? Int(((t - 0.5) / 0.4).rounded(.down)) : -1
            let shuffle = look >= 0 ? [0, -1, 0, 1, 0, -1][look % 6] : 0
            let sprite = look < 0 ? visitor[0] : visitor[look % 2 == 0 ? 1 : 2].enumerated().map { i, line in
                i == 2 && look % 3 == 2 ? visitorStep : line
            }
            put(sprite, x: x0 + shuffle, dy: dy, row: r, into: &row)
            return row

        case .chase:
            // A row of dots appears; a round chomper runs along it eating them, three little ghosts fleeing ahead, the
            // word revealed behind it. To erase it runs back the other way, the ghosts after it now, the word eaten away.
            guard drawing || erasing else { return holding ? base(r, width: width) : base(r, width: width, mark: false) }
            var row = base(r, width: width, mark: false)
            if drawing {
                let dotsIn = 0.5
                if s < dotsIn {                                                               // the dots appear
                    let upTo = markX + Int(Double(markWidth) * s / dotsIn)
                    if r == 1 { for x in stride(from: markX, to: min(upTo, markX + markWidth), by: 2) { row[x] = .accent("·") } }
                    return row
                }
                let q = (s - dotsIn) / (chaseDraw - dotsIn)
                let x = markX - 1 + Int((q * Double(markWidth + 14)).rounded())          // the chomper's column
                for c in 0..<markWidth where markX + c < x && markChar(r, c) != " " { row[markX + c] = .mark(markChar(r, c), c) }
                guard r == 1 else { return row }
                for d in stride(from: markX, to: markX + markWidth, by: 2) where d > x { row[d] = .accent("·") }
                let open = Int((s * 9).rounded(.down)) % 2 == 0
                place(open ? "◐" : "●", at: x, in: &row)
                for k in 0..<3 { place("∩", at: x + 4 + 3 * k + (Int((s * 6).rounded(.down)) + k) % 2, in: &row) }
                return row
            }
            row = base(r, width: width)
            let x = markX + markWidth - Int((e / chaseErase * Double(markWidth + 14)).rounded())
            for c in 0..<markWidth where markX + c > x { row[markX + c] = .blank }
            guard r == 1 else { return row }
            let open = Int((e * 9).rounded(.down)) % 2 == 0
            place(open ? "◑" : "●", at: x, in: &row)
            for k in 0..<3 { place("∩", at: x + 4 + 3 * k + (Int((e * 6).rounded(.down)) + k) % 2, in: &row) }
            return row

        case .starfield:
            // Stars stream past the whole banner at three depths; each pixel of the word streaks in as a near star and
            // settles, stands while the field streams behind it, then streaks away into the field.
            var row = [BannerCell](repeating: .blank, count: rowWidth(r, width: width))
            let span = Double(row.count + 2)
            for k in 0..<starCount {
                let seed = UInt32(truncatingIfNeeded: (k + 1) &* 2_654_435_761)
                guard Int(seed % 3) == r else { continue }
                let depth = Int((seed >> 8) % 3)
                let speed = [3.5, 8.0, 16.0][depth]
                let x0 = Double((seed >> 12) % 1000) / 1000 * span
                var x = (x0 - speed * s).truncatingRemainder(dividingBy: span)
                if x < 0 { x += span }
                if Int(x) - 1 >= 0, Int(x) - 1 < row.count { row[Int(x) - 1] = .star(["·", "•", "✦"][depth], depth) }
            }
            for c in 0..<markWidth where markChar(r, c) != " " {
                let home = markX + c
                let arrive = 0.5 + Double(c) / Double(markWidth) * 1.3 + Double(r) * 0.08
                let leave = Double(c) / Double(markWidth) * 0.9 + Double(2 - r) * 0.1
                guard drawing || holding || erasing else { continue }                            // the rest: stars alone
                if drawing && s < arrive {                                                       // streaking in
                    let x = home + Int(((arrive - s) * 60).rounded())
                    if s > arrive - 0.6, x < row.count { row[x] = .star("•", 2) }
                } else if erasing && e >= leave {                                                // streaking away
                    let x = home - Int(((e - leave) * 60).rounded())
                    if x >= 0 { row[x] = .star("•", 2) }
                } else {
                    row[home] = .mark(markChar(r, c), c)
                }
            }
            return row
        }
    }

    // MARK: the visitor and the chase (our own pixels)

    static let invadeDraw = 4.0, invadeErase = 3.6, invadeWord = 2.8
    static let chaseDraw = 3.2, chaseErase = 2.4
    static let starDraw = 2.4, starErase = 1.6, starCount = 18
    /// The visitor: dropping in or leaving (looking ahead), looking left, looking right — five cells by three rows.
    static let visitor: [[String]] = [
        [" ▄█▄ ", "█▀█▀█", "▘▝ ▘▝"],
        [" ▄█▄ ", "▀ ▀██", "▘▝ ▘▝"],
        [" ▄█▄ ", "██▀ ▀", "▘▝ ▘▝"],
    ]
    /// Its feet mid-shuffle.
    static let visitorStep = " ▘▝▘ "

    /// A sprite's cells on row `r`, its top `dy` rows down (negative: partly above the banner).
    static func put(_ sprite: [String], x: Int, dy: Int, row r: Int, into row: inout [BannerCell]) {
        let i = r - dy
        guard (0..<sprite.count).contains(i) else { return }
        for (j, ch) in Array(sprite[i]).enumerated() where ch != " " {
            let at = x + j
            if at >= 0, at < row.count { row[at] = .accent(ch) }
        }
    }
    static func place(_ ch: Character, at x: Int, in row: inout [BannerCell]) {
        if x >= 0, x < row.count { row[x] = .accent(ch) }
    }

    /// Pong: the word stands this long before the game and after it.
    static let pongIn = 0.8, pongOut = 0.8
    /// The ball's height (0 top … 2 bottom) `g` seconds into the game.
    static func ballY(_ g: Double) -> Double { wave(g * 2.6, 2) }
    /// A paddle's top row (0 or 1; it is two rows tall): where the ball was `lag` seconds ago, less `aim` — the left one
    /// quick and centred, the right one slower and reaching low, so they move on their own, never as a mirrored pair.
    static func paddle(_ g: Double, lag: Double, aim: Double) -> Int {
        min(1, max(0, Int((ballY(max(0, g - lag)) - aim).rounded())))
    }

    /// A triangle wave over 0…`span` at position `x`.
    static func wave(_ x: Double, _ span: Double) -> Double {
        guard span > 0 else { return 0 }
        let m = x.truncatingRemainder(dividingBy: 2 * span)
        return m <= span ? m : 2 * span - m
    }

    /// A triangle wave over 0…`span` (integer steps) at position `x`.
    static func triangle(_ x: Double, _ span: Double) -> Int {
        guard span > 0 else { return 0 }
        let m = x.truncatingRemainder(dividingBy: 2 * span)
        return Int((m <= span ? m : 2 * span - m).rounded())
    }
}
