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
/// in the word's own place, each paddle following the ball on its own. Then more, in our own pixels (no arcade sprite
/// copied, no game's name): a wave of visitors marching across, the word drawn or erased as they pass (`invade`); a
/// starfield the word assembles out of (`starfield`); four creatures each with its own way — a beetle that nibbles the
/// letters away, a moth that flutters and lands on one, ants carrying the pixels in and out, a spider lowering and lifting
/// the letters on its thread (`beetle`, `moth`, `ants`, `spider`); and a bulldozer that shoves the word off the edge
/// (`bulldoze`); a steam train whose cars set the letters down, and a bullet train that tears them away (`train`).
/// Everything a creature does stays in the word's own place: its three rows and its width.
enum WordmarkStyle: String, CaseIterable, Sendable {
    case grow, scan, letters, rows, pong, sine, rain, typewriter, invade, starfield, beetle, moth, ants, spider, bulldoze, train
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
    static let pongHold = 12.0, mothHold = 8.0
    static func holdTime(_ style: WordmarkStyle) -> Double {
        switch style { case .pong: pongHold; case .moth: mothHold; default: hold }
    }
    /// The visitors, the starfield, the creatures and the bulldozer take their own time: they have a story to tell.
    static func drawTime(_ style: WordmarkStyle) -> Double {
        switch style {
        case .invade: invadeDraw
        case .starfield: starDraw
        case .beetle: beetleTime
        case .ants: antsDraw
        case .spider: spiderTime
        case .train: trainDraw
        default: draw
        }
    }
    static func eraseTime(_ style: WordmarkStyle) -> Double {
        switch style {
        case .invade: invadeErase
        case .starfield: starErase
        case .beetle: beetleTime
        case .ants: antsErase
        case .spider: spiderTime
        case .bulldoze: dozeErase
        case .train: bulletErase
        default: erase
        }
    }
    static func period(of style: WordmarkStyle) -> Double { drawTime(style) + holdTime(style) + eraseTime(style) + rest }

    /// The rotation: the order they were made in.
    static let rotation: [WordmarkStyle] = WordmarkStyle.allCases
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
    static func frame(at t: Double, width: Int, setting: String = "rotate", exits: Bool = true) -> [[BannerCell]] {
        let (style, s, dozed) = locate(t, setting: setting, exits: exits)
        let from = drawTime(style) + holdTime(style)
        if dozed, s >= from {
            // The bulldozer's exit instead of the style's own erase; then the rest.
            let e = s - from
            if e < dozeErase { return (0..<3).map { cells(.bulldoze, row: $0, s: drawTime(.bulldoze) + holdTime(.bulldoze) + e, width: width) } }
            return (0..<3).map { base($0, width: width, mark: false) }
        }
        return (0..<3).map { cells(style, row: $0, s: s, width: width) }
    }

    // MARK: the bulldozer's occasional exit (the owner: "now and then, instead of a style's own erase")

    /// About one cycle in `exitShare` ends with the bulldozer — never two in a row, never after its own style's cycle,
    /// never its own style (it is already its erase), never the first cycle.
    static let exitShare: UInt64 = 5
    static func dozerExit(cycle n: Int, setting: String) -> Bool {
        func pick(_ k: Int) -> Bool {
            var x = UInt64(truncatingIfNeeded: k) &* 0xD1B5_4A32_D192_ED03
            x ^= x >> 31
            return x % exitShare == 0
        }
        guard n > 0, style(cycle: n, setting: setting) != .bulldoze, style(cycle: n - 1, setting: setting) != .bulldoze else { return false }
        return pick(n) && !pick(n - 1)
    }
    static func period(of style: WordmarkStyle, dozed: Bool) -> Double {
        dozed ? drawTime(style) + holdTime(style) + dozeErase + rest : period(of: style)
    }

    /// The style at `t` seconds into the animation, the seconds into its cycle, and whether the bulldozer ends it
    /// (cycles differ in length: pong's is longer, a bulldozer's exit takes its own time).
    static func locate(_ t: Double, setting: String, exits: Bool = true) -> (WordmarkStyle, Double, Bool) {
        let t = max(0, t)
        var n = 0, start = 0.0
        while true {
            let style = style(cycle: n, setting: setting), dozed = exits && dozerExit(cycle: n, setting: setting)
            let p = period(of: style, dozed: dozed)
            if t < start + p { let s = t - start; return (style, s < 1e-9 ? 0 : s, dozed) }  // never a hair past 0
            start += p; n += 1
        }
    }

    /// When cycle `n` starts.
    static func cycleStart(_ n: Int, setting: String, exits: Bool = true) -> Double {
        (0..<n).map { k in period(of: style(cycle: k, setting: setting), dozed: exits && dozerExit(cycle: k, setting: setting)) }.reduce(0, +)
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
            let half = Int(ballHalf(g).rounded())                                         // 0…5: half rows
            if half / 2 == r { row[ballX] = .accent(half % 2 == 0 ? "▀" : "▄") }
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
            // A wave of three visitors. Drawing: it drops in at the right end of the word's place and marches left, a
            // step at a time, the word drawn behind it. Erasing: it marches in from the left, the word gone behind it.
            guard drawing || erasing else { return holding ? base(r, width: width) : base(r, width: width, mark: false) }
            var row = base(r, width: width, mark: false)
            let t = drawing ? s : e
            let fw = formationWidth
            let left: Int, dy: Int
            if drawing {
                let steps = Int((max(0, t - invadeDrop) / invadeStep).rounded(.down))
                left = markX + markWidth - fw - steps
                dy = t < invadeDrop ? Int((-3 + 3 * ease(t / invadeDrop)).rounded()) : 0
            } else {
                left = markX - fw + Int((t / invadeEraseStep).rounded(.down))
                dy = 0
            }
            for c in 0..<markWidth where markX + c >= left + fw { mark(&row, r, c) }
            let leg = Int((t / 0.14).rounded(.down)) % 2
            for (k, design) in visitors.enumerated() {
                putIn(design[leg], x: left + k * (visitorWidth + 2), dy: dy, row: r, into: &row)
            }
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

        case .beetle:
            // Drawing: it crawls along the bottom row and the letters rise behind it. Erasing: it crawls along the middle
            // of the letters, nibbling them away.
            guard drawing || erasing else { return base(r, width: width, mark: holding) }
            var row = base(r, width: width, mark: false)
            let x = markX - 2 + Int((p * Double(markWidth + 3)).rounded(.down))
            let chew = Int((s * 8).rounded(.down)) % 2 == 0
            if drawing {
                for c in 0..<markWidth where markX + c < x { mark(&row, r, c) }
                if r == 2 { placeIn("◖", at: x, in: &row); placeIn(chew ? "◗" : "●", at: x + 1, in: &row) }
            } else {
                for c in 0..<markWidth where markX + c > x + 1 { mark(&row, r, c) }
                if r == 1 { placeIn("◖", at: x, in: &row); placeIn(chew ? "◗" : "●", at: x + 1, in: &row) }
                if r != 1, chew, inWord(x + 2) { row[x + 2] = .blank }                     // a bite out of the letter ahead
            }
            return row

        case .moth:
            // Drawn and erased as it grows; in its hold a moth flutters about the word, lands on a letter a while, and
            // flutters off.
            if !holding { return cells(.grow, row: r, s: drawing ? s : s - (held - hold), width: width) }
            var row = base(r, width: width)
            guard h > 0.8, h < held - 0.8 else { return row }
            let (mx, my, landed) = mothAt(h - 0.8)
            if my == r {
                let open = landed || Int((h * 10).rounded(.down)) % 2 == 0
                placeIn(open ? "ʚ" : "˘", at: mx, in: &row)
                placeIn(open ? "ɞ" : "˘", at: mx + 1, in: &row)
            }
            return row

        case .ants:
            // A line of ants carries the pixels in, column by column, along the bottom row (each with its pixel held above
            // it); to erase, they carry them out the same way, to the left.
            guard drawing || erasing else { return base(r, width: width, mark: holding) }
            var row = base(r, width: width, mark: false)
            let speed = 24.0, right = markX + markWidth - 1
            let legs: Character = Int((s * 10).rounded(.down)) % 2 == 0 ? "ж" : "җ"
            for c in 0..<markWidth {
                let x: Int
                if drawing {
                    let arrive = antsFirst + Double(c) * antsGap
                    if s >= arrive { mark(&row, r, c); continue }
                    let start = arrive - Double(right - markX - c) / speed
                    guard s >= start else { continue }
                    x = right - Int(((s - start) * speed).rounded(.down))
                } else {
                    let leave = 0.2 + Double(c) * antsGap
                    if e < leave { mark(&row, r, c); continue }
                    x = markX + c - Int(((e - leave) * speed).rounded(.down))
                }
                if r == 2 { placeIn(legs, at: x, in: &row) }
                if r == 1 { placeIn("▪", at: x, in: &row) }
            }
            return row

        case .spider:
            // Drawing: a spider lets each letter down on its thread, one after another, and climbs back up. Erasing: it
            // drops down beside each letter and pulls it up out of sight.
            guard drawing || erasing else { return base(r, width: width, mark: holding) }
            var row = base(r, width: width, mark: false)
            let t = drawing ? s : e
            for k in 0..<7 {
                let u = t - 0.1 - Double(k) * spiderSlot
                let thread = k < 6 ? markX + 5 * k + 4 : markX + 5 * k - 1
                var shift: Int?, at: Int?
                if drawing {
                    if u < 0 { continue }
                    if u < 0.1 { at = 0 }
                    else if u < 0.3 { let n = u < 0.2 ? 2 : 1; shift = n; at = 2 - n }
                    else { shift = 0; let up = 2 - Int(((u - 0.3) / 0.05).rounded(.down)); at = up >= 0 ? up : nil }
                } else {
                    if u < 0 { shift = 0 }
                    else if u < 0.1 { shift = 0; at = min(2, Int((u / 0.04).rounded(.down))) }
                    else if u < 0.4 { let n = 1 + Int(((u - 0.1) / 0.1).rounded(.down)); shift = n; at = max(0, 2 - n) }
                }
                if let n = shift {
                    for j in 0..<4 {
                        let c = 5 * k + j
                        if r + n <= 2, markChar(r + n, c) != " " { row[markX + c] = .mark(markChar(r + n, c), c) }
                    }
                }
                if let sr = at {
                    if r < sr { placeIn("│", at: thread, in: &row) }
                    if r == sr { placeIn("ѫ", at: thread, in: &row) }
                }
            }
            return row

        case .bulldoze:
            // Drawn as it grows; to erase, a bulldozer drives in from the left, its blade shoving the letters ahead of it
            // into a tumbling pile that goes over the far edge, and drives off.
            guard erasing else { return cells(.grow, row: r, s: drawing || holding ? s : s - (eraseT - erase), width: width) }
            var row = base(r, width: width, mark: false)
            let x = markX - dozerWidth + Int((p * Double(markWidth + dozerWidth + 1)).rounded(.down))
            let blade = x + dozerWidth - 1
            let pushed = (0..<markWidth).filter { markX + $0 <= blade && markChar(r, $0) != " " }.count
            let pile = pushed == 0 ? 0 : min(pushed, 1 + pushed / 3)
            for c in 0..<markWidth where markX + c > blade + pile { mark(&row, r, c) }
            let tumble: [Character] = ["▓", "█", "▚", "▒", "▞", "▄"]
            for i in 0..<pile where inWord(blade + 1 + i) {
                row[blade + 1 + i] = .mark(tumble[(i * 3 + r * 5 + Int((e * 9).rounded(.down))) % tumble.count], blade + 1 + i - markX)
            }
            putIn(dozer[Int((e * 10).rounded(.down)) % 2], x: x, dy: 0, row: r, into: &row)
            return row

        case .train:
            // Drawing: a steam train runs in from the right, puffing, and the word stands behind its last car. Erasing: a
            // bullet train, longer than the word's place, rushes through from the left in big steps, tearing the letters
            // away, a blur fading behind it.
            guard drawing || erasing else { return base(r, width: width, mark: holding) }
            var row = base(r, width: width, mark: false)
            if drawing {
                let len = steamTrain(0)[0].count
                let x = markX + markWidth - Int((p * Double(markWidth + len)).rounded(.down))
                for c in 0..<markWidth where markX + c >= x + len { mark(&row, r, c) }
                putIn(steamTrain(Int((s * 8).rounded(.down)) % 2), x: x, dy: 0, row: r, into: &row)
                if r == 0 {                                                         // steam: left behind, fading
                    let every = 0.12, last = (s / every).rounded(.down) * every
                    for k in 0..<5 {
                        let at = last - Double(k) * every, age = s - at
                        guard at >= 0 else { continue }
                        let fx = markX + markWidth - Int((at / trainDraw * Double(markWidth + len)).rounded(.down)) + 3
                        let depth = max(0, 2 - Int((age / 0.2).rounded(.down)))
                        if inWord(fx), row[fx] == .blank { row[fx] = .star(["·", "◦", "○"][depth], depth) }
                    }
                }
                return row
            }
            let head = markX - 1 + Int((p * Double(markWidth + bulletLength + blurLength)).rounded(.down))
            for x in markX..<markX + markWidth {
                if x > head { mark(&row, r, x - markX); continue }
                let i = head - x                                                    // 0: the tip of the nose
                if i < bulletNose[r].count {
                    let ch = Array(bulletNose[r])[bulletNose[r].count - 1 - i]
                    row[x] = ch == " " ? .blank : .accent(ch)
                } else if i < bulletLength {
                    let j = i - bulletNose[r].count
                    row[x] = .accent(r == 0 ? "▄" : r == 2 ? "▀" : (j % 12 == 11 ? "▐" : j % 4 == 0 ? "█" : "▀"))
                } else if i < bulletLength + blurLength {
                    let k = i - bulletLength
                    row[x] = .star(["▓", "▓", "▒", "▒", "▒", "░", "░", "░", "░", "░"][min(9, k * 10 / blurLength)], k < blurLength / 4 ? 2 : k < blurLength / 2 ? 1 : 0)
                }
            }
            return row
        }
    }

    // MARK: the visitors, the creatures and the bulldozer (our own pixels)

    static let invadeDrop = 0.4, invadeStep = 0.075, invadeEraseStep = 0.05
    static let invadeDraw = 3.2, invadeErase = 3.2
    static let starDraw = 2.4, starErase = 1.6, starCount = 18
    static let beetleTime = 2.6
    static let antsFirst = 1.45, antsGap = 0.045, antsDraw = 3.1, antsErase = 3.2
    static let spiderSlot = 0.38, spiderTime = 3.1
    static let dozeErase = 3.6
    static let trainDraw = 3.6, bulletErase = 1.4, bulletLength = 76, blurLength = 14

    /// The steam train, side on, facing left: the locomotive (funnel, boiler, cab, wheels in two steps) and three cars.
    static func steamTrain(_ step: Int) -> [String] {
        let loco = ["   ▐▌  ▄▄▄", "▄█████▄█▀█", step == 0 ? " ●○● ●○●▀ " : " ○●○ ○●○▀ "]
        let car = ["  ▄▄▄▄▄ ", "═▐█████▌", step == 0 ? "  ●   ● " : "  ○   ○ "]
        return (0..<3).map { loco[$0] + String(repeating: car[$0], count: 3) }
    }
    /// The bullet train's sloped nose (its tip at the right); its body is drawn behind it, longer than the word's place.
    static let bulletNose = ["▄▄▖   ", "███▙▄ ", "▀▀▀▀▀▘"]

    /// Three visitors, seven cells by three rows, each with its feet in two steps.
    static let visitorWidth = 7
    static let visitors: [[[String]]] = [
        [[" ▄███▄ ", "██ █ ██", "▀▄▀ ▀▄▀"], [" ▄███▄ ", "██ █ ██", "▄▀ ▀ ▀▄"]],
        [["▝▄   ▄▘", "▟█▀█▀█▙", "▘ ▀ ▀ ▝"], ["▗▀   ▀▖", "▟█▀█▀█▙", " ▝▘ ▝▘ "]],
        [["  ▄█▄  ", "▄█▀█▀█▄", "▀ ▄▀▄ ▀"], ["  ▄█▄  ", "▄█▀█▀█▄", " ▀ ▀ ▀ "]],
    ]
    static var formationWidth: Int { visitors.count * (visitorWidth + 2) - 2 }

    /// The bulldozer, side on, facing right: cab, body and arm, the blade at its front, its tracks in two steps.
    static let dozerWidth = 12
    static let dozer: [[String]] = [
        ["   ▗▛▀▀▜▖  ▐", "▗▄▄█▄▄▄█▄▄═▐", "◖○●○●○●○●◗ ▐"],
        ["   ▗▛▀▀▜▖  ▐", "▗▄▄█▄▄▄█▄▄═▐", "◖●○●○●○●○◗ ▐"],
    ]

    /// The moth `g` seconds into its flight: where it is, and whether it has landed (on the top of the A).
    static func mothAt(_ g: Double) -> (Int, Int, Bool) {
        let landX = markX + 16, landFrom = 2.4, landTo = 4.0
        if g >= landFrom && g < landTo { return (landX, 0, true) }
        var x = Double(markX + 2) + Double(markWidth - 6) * (0.5 + 0.32 * sin(g * 2.3) + 0.14 * sin(g * 7.1 + 1))
        var y = 1 + 0.9 * sin(g * 3.7) + 0.4 * sin(g * 11 + 2)
        if g > 4.6 { x += (g - 4.6) * 30 }                                                    // off to the right
        if g >= landFrom - 0.5 && g < landFrom {                                              // homing in
            let w = (g - (landFrom - 0.5)) / 0.5
            x = x * (1 - w) + Double(landX) * w
            y *= 1 - w
        }
        return (Int(x.rounded()), min(2, max(0, Int(y.rounded()))), false)
    }

    static func inWord(_ x: Int) -> Bool { x >= markX && x < markX + markWidth }
    /// Column `c` of the word, on row `r`, as it stands.
    static func mark(_ row: inout [BannerCell], _ r: Int, _ c: Int) {
        if markChar(r, c) != " " { row[markX + c] = .mark(markChar(r, c), c) }
    }
    static func placeIn(_ ch: Character, at x: Int, in row: inout [BannerCell]) {
        if inWord(x) { row[x] = .accent(ch) }
    }
    /// A sprite's cells on row `r` inside the word's place only (its blanks clear what is under it).
    static func putIn(_ sprite: [String], x: Int, dy: Int, row r: Int, into row: inout [BannerCell]) {
        let i = r - dy
        guard (0..<sprite.count).contains(i) else { return }
        for (j, ch) in Array(sprite[i]).enumerated() where inWord(x + j) {
            row[x + j] = ch == " " ? .blank : .accent(ch)
        }
    }

    /// Pong: the word stands this long before the game and after it.
    static let pongIn = 0.8, pongOut = 0.8
    /// The ball's height (0 top … 2 bottom) `g` seconds into the game.
    static func ballY(_ g: Double) -> Double { ballHalf(g) / 2 }
    /// The ball's height in half rows (0 … 5): a square pixel like the word's own (▀ or ▄).
    static func ballHalf(_ g: Double) -> Double { wave(g * 5.2, 5) }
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
