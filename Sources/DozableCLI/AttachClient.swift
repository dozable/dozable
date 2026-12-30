// The terminal client of `doz attach` / `run` / `up` — SandboxLab's `attach` (576.03/581) ported:
// the tty in raw mode, bytes relayed to the host (which relays them to the guest's deckhold
// session), window resizes as RESIZE frames, and REATTACH: hibernating closes the connection
// while the session lives on in the guest, so the client reconnects and the host holds it until the
// sandbox runs again. When the host says the session is over (`ClientWire` notice) it exits with
// the program's exit code. Ctrl-] (or --detach-key) detaches; so does closing the terminal, or
// SIGTERM / SIGINT. A stdin that is not a terminal is typed until it ends, then the client keeps
// showing the session until the program exits (so `doz run NAME -- CMD < /dev/null` works).
import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost
import DozableTUI

nonisolated(unsafe) private var savedTermios = termios()
nonisolated(unsafe) private var rawMode = false
nonisolated(unsafe) private var socketFD: Int32 = -1
/// Keys typed before the FIRST connection is up (typing ahead of `up`/`run`): sent once it is.
/// After that nothing is queued — a held client's keys are dropped (never typed into a frozen guest).
nonisolated(unsafe) private var typedAhead: Data? = Data()
private let socketLock = NSLock()

private func setSocket(_ fd: Int32) {
    socketLock.lock()
    socketFD = fd
    let early = fd >= 0 ? typedAhead : nil
    if fd >= 0 { typedAhead = nil }
    socketLock.unlock()
    if let early, !early.isEmpty { UnixSocket.writeAll(fd, early) }
}
private func currentSocket() -> Int32 { socketLock.lock(); defer { socketLock.unlock() }; return socketFD }

/// 594 (W17): the session attached and the sandbox's default session, as the host said.
nonisolated(unsafe) private var _attached: (session: String, defaultSession: String?)?
private func setAttached(_ s: String, _ d: String?) { socketLock.lock(); _attached = (s, d); socketLock.unlock() }
private var attachedSession: (session: String, defaultSession: String?)? { socketLock.lock(); defer { socketLock.unlock() }; return _attached }

/// Send keys, or keep them for the first connection (bounded).
private func typeOrKeep(_ bytes: Data) {
    socketLock.lock()
    if socketFD < 0, typedAhead != nil {
        if typedAhead!.count + bytes.count <= 65536 { typedAhead!.append(bytes) }
        socketLock.unlock()
        return
    }
    let fd = socketFD
    socketLock.unlock()
    if fd >= 0 { UnixSocket.writeAll(fd, bytes) }
}

/// 594 (W13): the modes the session's bytes left set in the OUTER terminal, and whether they were
/// undone. `outputLock` orders the session's bytes and the restore: once restored, nothing more of the
/// session is written (the restore is always after its last byte).
nonisolated(unsafe) private var outerModes = TerminalModes()
nonisolated(unsafe) private var outerRestored = false
private let outputLock = NSLock()

/// Write session bytes to the terminal (following the modes they set) — unless it was restored, or the
/// Ctrl-] menu is up (599: its line stays; the repaint that closes it brings the screen up to date).
private func writeSession(_ bytes: ArraySlice<UInt8>) {
    guard !bytes.isEmpty else { return }
    outputLock.lock(); defer { outputLock.unlock() }
    guard !outerRestored, !menuOpen else { return }
    // 599 (594.B4): while doz owns the title, the session's own title sequences are taken out.
    let out = titleFilter != nil ? titleFilter!.feed(bytes) : Array(bytes)
    // 823: while the client waits for the terminal to say where its cursor is, the program's bytes wait too.
    if heldOutput != nil { heldOutput! += out; return }
    emitSessionLocked(out)
}

/// The session's bytes (title already filtered) to the terminal: through the frame's filter when the frame shows.
/// Under `outputLock`.
private func emitSessionLocked(_ bytes: [UInt8]) {
    var out = bytes
    if var f = frameFilter, panel == nil {
        // At most one draw per 50 ms: a burst's later draws wait for `flushFrameLater` (the frame's state is the filter's).
        let before = f.draws
        out = f.feed(bytes, draw: Date().timeIntervalSince(lastFrameDraw) >= frameCoalesce)
        if f.draws != before { lastFrameDraw = Date() }
        for _ in 0..<f.takeProgramCursorQueries() { cursorAsks.append(false) }
        if cursorAsks.count > 64 { cursorAsks.removeFirst(cursorAsks.count - 64) }   // a terminal that never answers
        frameFilter = f
        if f.needsCursor { scheduleCursorAskLocked() } else if f.dirty { scheduleFrameFlushLocked() }
    }
    let mouseBefore = frameMouseStateLocked()
    let reportingBefore = MouseModes.reporting(outerModes.dec)
    outerModes.feed(out)
    // 826: the program turned tracking off — every tracking mode off at the terminal, whichever it reset.
    if reportingBefore, !MouseModes.reporting(outerModes.dec) { out += Array(MouseModes.trackingOff.utf8) }
    UnixSocket.writeAll(STDOUT_FILENO, Data(out))
    // 825: the program turned mouse reporting on or off — the frame's indicator follows.
    if frameMouseStateLocked() != mouseBefore, var f = frameFilter, panel == nil, !menuOpen {
        f.lines = frameLinesLocked(terminalSize())
        let o = f.markDirty()
        frameFilter = f
        if !o.isEmpty { UnixSocket.writeAll(STDOUT_FILENO, Data(o)) }
        if f.needsCursor { scheduleCursorAskLocked() }
    }
}

/// The frame is drawn at most this often (a burst of clears draws it once).
private let frameCoalesce: TimeInterval = 0.05
nonisolated(unsafe) private var lastFrameDraw = Date.distantPast
nonisolated(unsafe) private var frameFlushScheduled = false

/// A dirty frame drawn once the burst is past (50 ms). Under `outputLock`.
private func scheduleFrameFlushLocked() {
    guard !frameFlushScheduled else { return }
    frameFlushScheduled = true
    DispatchQueue.global().asyncAfter(deadline: .now() + frameCoalesce) {
        outputLock.withLock {
            frameFlushScheduled = false
            guard var f = frameFilter, f.dirty, panel == nil, !menuOpen, heldOutput == nil, !outerRestored else { return }
            let out = f.flush()
            frameFilter = f
            if !out.isEmpty { lastFrameDraw = Date(); UnixSocket.writeAll(STDOUT_FILENO, Data(out)) }
            if f.needsCursor { scheduleCursorAskLocked() }
        }
    }
}

// MARK: 823 — the terminal frame (`ui.terminal_frame`, `--frame`) and watching (`--watch`, the menu's w / c)

/// The frame's filter while the frame shows (nil: no frame — not asked for, not a terminal, too few rows). Under `outputLock`.
nonisolated(unsafe) private var frameFilter: TerminalFrameFilter?
/// Asked for (the flag over the setting) — whether it shows also depends on the terminal's rows.
nonisolated(unsafe) private var frameWanted = false
/// What the frame says (under `outputLock`): the session, where it runs, a watcher's oversize note.
nonisolated(unsafe) private var frameSession = ""
nonisolated(unsafe) private var framePlace = ""
nonisolated(unsafe) private var frameOversize: String?
/// The detach key's name ("Ctrl-]"; nil: none — no menu).
nonisolated(unsafe) private var frameKey: String?
/// Watching (read-only) — under `socketLock`. The daemon enforces it; the client sends no key and no size either.
nonisolated(unsafe) private var watching = false
/// A watched session's own size (its holder's), for the oversize note. Under `outputLock`.
nonisolated(unsafe) private var watchedSize: TermSize?
/// The cursor-position questions out, in the order asked (true: the client's own, false: the program's). Under `outputLock`.
nonisolated(unsafe) private var cursorAsks: [Bool] = []
/// The program's bytes held while the client's own question is out (nil: none is). Under `outputLock`.
nonisolated(unsafe) private var heldOutput: [UInt8]?
nonisolated(unsafe) private var cursorAskScheduled = false
nonisolated(unsafe) private var cursorAskGeneration = 0
nonisolated(unsafe) private var lastWatchNotice = Date.distantPast
/// A short message the frame shows in place of the mode for 3 s (a watcher's key). Under `outputLock`.
nonisolated(unsafe) private var frameFlash: String?
nonisolated(unsafe) private var frameFlashGeneration = 0
/// 850: a notice shown as a toast on the frame (`shown`: how much of it is in while it slides in; nil: all). Under `outputLock`.
nonisolated(unsafe) private var frameToast: (text: String, shown: Int?)?
nonisolated(unsafe) private var frameToastGeneration = 0
/// A watcher's key is answered at most this often.
private let watchHintInterval: TimeInterval = 3

// MARK: 859 — what the agent needs from you (the daemon's `attention` notice), under `outputLock`

/// The attached session's attention as the frame says it (nil: working, idle or none), since when it waits, how many other
/// sessions wait on you, whether the waiting word is lit now (the blink — style only), and the blink chain's number.
nonisolated(unsafe) private var frameAttention: FrameAttention?
nonisolated(unsafe) private var frameAttentionSince: Date?
nonisolated(unsafe) private var frameOthers = 0
/// 872: "PLACE/SESSION" of the other session that has waited longest (the frame names it while there is room).
nonisolated(unsafe) private var frameFirstOther: String?
nonisolated(unsafe) private var frameWaitingLit = false
nonisolated(unsafe) private var attentionBlinkGeneration = 0
/// What reaches the terminal app on entering waiting (the settings, read once per attach).
nonisolated(unsafe) private var attentionSignals = AttentionSignals()
/// The blink's length: 10 s; a guarded test run may shorten it (`DOZ_TEST_ATTENTION_BLINK_SECONDS`).
private let attentionBlinkSeconds: TimeInterval = {
    let env = ProcessInfo.processInfo.environment
    guard TestSafety.guarded(env), let s = env["DOZ_TEST_ATTENTION_BLINK_SECONDS"].flatMap(Double.init), s > 0 else { return AttentionBlink.seconds }
    return s
}()

/// The daemon said what the session needs from you (on attach and at each change): the frame's words, the waiting word's flash
/// (10 s from when it began waiting, then lit; a late attach sees it lit), the title's prefix and — once, on entering
/// waiting — the bell and the terminal's notification when turned on.
private func attentionChanged(_ n: AttentionNotice) {
    let place = outputLock.withLock { framePlace }
    let session = outputLock.withLock { frameSession }
    let (titleChanged, signal, gen): (Bool, String, Int) = outputLock.withLock {
        let was = frameAttention
        let now = FrameAttention(n.here)
        frameAttention = now
        // 872: ui.attention_others off: other sessions' waiting is not shown (this session's own still is).
        frameOthers = attentionSignals.others ? n.others : 0
        frameFirstOther = attentionSignals.others ? n.firstOther : nil
        if now == .waiting {
            if was != .waiting || frameAttentionSince == nil { frameAttentionSince = n.here?.since ?? Date() }
        } else {
            frameAttentionSince = nil
        }
        frameWaitingLit = now == .waiting && AttentionBlink.lit(since: frameAttentionSince ?? Date(), now: Date(), reduced: motionReduced,
                                                              seconds: attentionBlinkSeconds)
        attentionBlinkGeneration += 1
        let signal = outerRestored ? "" : attentionSignals.entering(was: was, now: now, session: session, place: place,
                                                                    termProgram: ProcessInfo.processInfo.environment["TERM_PROGRAM"])
        return ((was == .waiting) != (now == .waiting), signal, attentionBlinkGeneration)
    }
    if !signal.isEmpty { outputLock.withLock { if !outerRestored { UnixSocket.writeAll(STDOUT_FILENO, Data(signal.utf8)) } } }
    if titleChanged { setTitle() }
    refreshFrame()
    scheduleBlink(gen)
    startSpinner()
}

// MARK: 859 — the working spinner (owner: "a grid of dots animating in a circle")

/// The spinner's frame and its chain's number. Under `outputLock`.
nonisolated(unsafe) private var frameSpinIndex = 0
nonisolated(unsafe) private var spinnerGeneration = 0
nonisolated(unsafe) private var spinnerRunning = false

/// The spinner's glyph now: still with `ui.motion reduced`, none with colour off (the word alone). Under `outputLock`.
private func spinnerGlyphLocked() -> Character? {
    if frameDepth() == .none { return nil }
    return motionReduced ? Spinner.still : Spinner.frame(frameSpinIndex)
}

/// While the attached session is working and the frame shows: one step every `Spinner.step` (4 a second) — ONLY the
/// spinner's cell redrawn (`TerminalFrameFilter.patch`), and only when that needs no question to the terminal; a step is
/// skipped while the menu, the panel or a toast shows, or a DSR is out. The chain ends the moment the session leaves
/// working, the frame goes, or the terminal is put back (a new one starts when working comes again).
private func startSpinner() {
    let gen: Int? = outputLock.withLock {
        guard frameAttention == .working, frameFilter != nil, !outerRestored, !motionReduced, frameDepth() != .none, !spinnerRunning else {
            return nil
        }
        spinnerRunning = true
        spinnerGeneration += 1
        return spinnerGeneration
    }
    guard let gen else { return }
    spinnerStep(gen)
}

private func spinnerStep(_ gen: Int) {
    DispatchQueue.global().asyncAfter(deadline: .now() + Spinner.step) {
        let goOn: Bool = outputLock.withLock {
            guard spinnerGeneration == gen, frameAttention == .working, frameFilter != nil, !outerRestored else {
                if spinnerGeneration == gen { spinnerRunning = false }
                return false
            }
            guard var f = frameFilter, !menuOpen, panel == nil, frameToast == nil, heldOutput == nil, f.drawsWithoutAsking, !f.dirty else {
                return true                                   // skipped: the frame stays as it is
            }
            frameSpinIndex = (frameSpinIndex + 1) % Spinner.frames.count
            let size = terminalSize()
            let lines = frameLinesLocked(size)
            f.lines = lines
            if let info = lines.last.map({ String(decoding: $0, as: UTF8.self) }), let c = Spinner.cell(in: info),
               let out = f.patch(col: c.col, cell: c.cell) {
                UnixSocket.writeAll(STDOUT_FILENO, Data(out))
            }
            frameFilter = f
            return true
        }
        if goOn { spinnerStep(gen) }
    }
}

/// `ui.motion reduced`: the waiting word is lit at once, no flash.
private var motionReduced: Bool { motionSetting == "reduced" }

/// The blink's next step: the waiting word's look swapped, drawn ONLY when that needs no question to the terminal
/// (`TerminalFrameFilter.drawsWithoutAsking`) and nothing is over the row (the menu, the panel, a toast) — else the step is
/// skipped (the program's output is never held for it). After the window it stays lit; the next redraw draws it so.
private func scheduleBlink(_ gen: Int) {
    let next: Date? = outputLock.withLock {
        guard attentionBlinkGeneration == gen, frameAttention == .waiting, let since = frameAttentionSince else { return nil }
        return AttentionBlink.nextStep(since: since, now: Date(), reduced: motionReduced, seconds: attentionBlinkSeconds)
    }
    guard let next else { return }
    DispatchQueue.global().asyncAfter(deadline: .now() + max(0.01, next.timeIntervalSinceNow)) {
        let goOn: Bool = outputLock.withLock {
            guard attentionBlinkGeneration == gen, frameAttention == .waiting, let since = frameAttentionSince else { return false }
            let lit = AttentionBlink.lit(since: since, now: Date(), reduced: motionReduced, seconds: attentionBlinkSeconds)
            guard lit != frameWaitingLit else { return true }
            guard var f = frameFilter, !outerRestored, !menuOpen, panel == nil, frameToast == nil, heldOutput == nil, f.drawsWithoutAsking else {
                // Skipped; once the window is over it is lit for the next redraw whatever happened.
                if AttentionBlink.nextStep(since: since, now: Date(), reduced: motionReduced, seconds: attentionBlinkSeconds) == nil { frameWaitingLit = true }
                return true
            }
            frameWaitingLit = lit
            f.lines = frameLinesLocked(terminalSize())
            let out = f.markDirty()
            frameFilter = f
            if !out.isEmpty { lastFrameDraw = Date(); UnixSocket.writeAll(STDOUT_FILENO, Data(out)) }
            return true
        }
        if goOn { scheduleBlink(gen) }
    }
}

/// A new session is attached (the menu switched): what was said of the old one goes.
private func resetAttention() {
    outputLock.withLock {
        frameAttention = nil
        frameAttentionSince = nil
        frameOthers = 0
        frameFirstOther = nil
        frameWaitingLit = false
        attentionBlinkGeneration += 1
        spinnerGeneration += 1
        spinnerRunning = false
    }
}

private func isWatching() -> Bool { socketLock.withLock { watching } }
private func frameShowing() -> Bool { outputLock.withLock { frameFilter != nil } }

/// 840: the rows the frame keeps now (0: no frame; 2: the neutral theme's border line above its info row).
private func frameReserved() -> Int { outputLock.withLock { frameFilter?.reserved ?? 0 } }

/// The size this client gives the session: none while watching (0×0 — it never resizes it), the frame's rows fewer.
private func sessionSizeNow() -> TermSize {
    if isWatching() { return TermSize(cols: 0, rows: 0) }
    return TerminalFrame.sessionSize(terminalSize(), reserved: frameReserved())
}

/// The frame's depth of colour.
private func frameDepth() -> NotRunningPanel.Depth { NotRunningPanel.depth(colour: Terminal.current.colour) }

/// 840: how many rows the frame keeps on a terminal this size with the theme now (0: none). Under `outputLock`.
private func frameReservedFor(rows: Int) -> Int {
    TerminalFrame.reserved(theme: frameTheme, depth: frameDepth(), rows: rows, border: frameBorder)
}

/// 859: the row's words now — the session, where, its folder (855), what the agent needs from you, the others waiting and
/// the waiting word lit (the blink). One value for the drawing and the click's hit test, so they always agree. Under `outputLock`.
private func frameWordsLocked() -> FrameWords {
    FrameWords(session: frameSession, place: framePlace, folder: frameFolder, attention: frameAttention, others: frameOthers, lit: frameWaitingLit,
               behind: frameHolder?.behind == true || attachBehindLocked() != nil,
               spinner: spinnerGlyphLocked(), firstOther: frameFirstOther)
}

// MARK: 942 — the session's holder, or this attach, on an older doz (the frame's ↻, the menu's line)

/// The daemon's version as its last `attached` answer said it (nil: an older daemon, which does not say). Under `outputLock`.
nonisolated(unsafe) private var frameDaemonVersion: String?
/// The attached session's holder as its row last said it (a session on this Mac; nil: not judged). Under `outputLock`.
nonisolated(unsafe) private var frameHolder: MacHolderRow?
/// What the frame-off notice last said was behind (it is said once per change). Under `outputLock`.
nonisolated(unsafe) private var behindNoticed: String?

/// The running doz's version when it is newer than this attach's own. Under `outputLock`.
private func attachBehindLocked() -> String? { AttachBehind.decide(this: DozableCommand.version, daemon: frameDaemonVersion) }

/// With the frame off, the bottom row says once (per change) what is behind and what to do.
private func noticeBehind() {
    let line: String? = outputLock.withLock {
        guard frameFilter == nil else { return nil }
        let words = AttachBehind.notice(session: frameSession, holder: frameHolder, attachBehind: attachBehindLocked(), this: DozableCommand.version)
        guard words != behindNoticed else { return nil }
        behindNoticed = words
        return words
    }
    if let line { showNotice(BridgeNotice("outdated", line)) }
}

/// The frame's rows for the terminal now, top to bottom. While the not-running panel shows, the frame says the program
/// ended or crashed, with its exit code (840). Under `outputLock`.
private func frameLinesLocked(_ size: TermSize) -> [[UInt8]] {
    let mode: TerminalFrame.Mode = socketLock.withLock { watching } ? .watch : .control
    let rows = max(Int(size.rows), TerminalFrame.minimumRows)
    // 859: the words — with what the agent needs from you, the others waiting, and the waiting word lit (the blink).
    let words = frameWordsLocked()
    let lines = TerminalFrame.lines(words, mode: mode, cols: Int(size.cols), rows: rows,
                                    depth: frameDepth(), key: frameKey, oversize: mode == .watch ? frameOversize : nil, flash: frameFlash,
                                    theme: frameTheme, mouse: frameMouseStateLocked(),
                                    ended: panel.map { TerminalFrame.Ended(exitCode: $0.exitCode.map(Int.init)) }, border: frameBorder)
    // 850: a notice shows as a toast on top of the frame's row (its left part stays), while the program runs.
    if let toast = frameToast, panel == nil {
        return TerminalFrame.withToast(lines, toast.text, cols: Int(size.cols), depth: frameDepth(), shown: toast.shown).map { Array($0.utf8) }
    }
    return lines.map { Array($0.utf8) }
}
/// `ui.terminal_frame_theme`: how the row is drawn (the menu's `t` changes it for this attach at once). Under `outputLock`.
nonisolated(unsafe) private var frameTheme = TerminalFrame.Theme.neutral
/// 843: `ui.terminal_frame_border` — the border row above the info row (every theme, from 20 rows); the chooser's `b` and
/// Enter change it for this attach at once. Under `outputLock`.
nonisolated(unsafe) private var frameBorder = true
/// 843: the terminal's size at the last SIGWINCH acted on (`WinchSizes`).
nonisolated(unsafe) private var winchSizes = WinchSizes()
/// 843: the border as the open chooser shows it (`b` toggles it; Enter saves it, Esc forgets it). Under `outputLock`.
nonisolated(unsafe) private var menuBorder = true

// MARK: 855 — the session's reference (its folder in the frame; Ctrl-] y and a click on its name copy it)

/// What the attached session's reference is made of (`SessionReference.Input` — no argv, no environment), read off the
/// keyboard's path after each attach answer and switch, and again now and then (a shell that `cd`s). Under `outputLock`.
nonisolated(unsafe) private var frameRef: SessionReference.Input?
/// The folder the frame shows after the place (with `~`; nil: none known). Under `outputLock`.
nonisolated(unsafe) private var frameFolder: String?
/// 855: the copy choices' chosen row while they are open (nil: not open). Under `outputLock`.
nonisolated(unsafe) private var menuCopy: Int?
/// How often the frame's folder is read again while attached to a session on this Mac.
private let frameFolderInterval: TimeInterval = 5

/// 885: `sessions` for ONE session's rows (`session` set): the daemon dials that session's socket alone and sends its row
/// alone. An older daemon ignores the field and answers every row, so the caller still picks its row by name.
func oneSessionRequest(_ sandbox: String, _ session: String) -> HostRequest {
    var r = HostRequest(.sessions, name: sandbox)
    r.session = session
    return r
}

/// The session's reference as the store says it now (nil: it cannot be read — no daemon, no such session). A sandbox's
/// folder is its folder on the Mac.
private func readReference(store: DozableStore, sandbox: String, session: String) -> (input: SessionReference.Input, holder: MacHolderRow?)? {
    guard let m = try? HostClient.request(oneSessionRequest(sandbox, session), store: store, autostart: false),
          m.ok == true, let rows = try? m.result?.decode([SessionRow].self),
          let row = rows.first(where: { $0.name == session }) else { return nil }
    var folder: String?
    if !MacPlace.isPlace(sandbox) {
        var ls = HostRequest(.ls)
        ls.withSessions = false
        if let a = try? HostClient.request(ls, store: store, autostart: false), a.ok == true,
           let boxes = try? a.result?.decode([SandboxInfo].self) {
            folder = boxes.first { $0.name == sandbox }?.folder
        }
    }
    return (SessionReference.Input(place: sandbox, row: row, sandboxFolder: folder), row.ended ? nil : row.holder)
}

/// Read the attached session's reference off the keyboard's path; the frame shows its folder when it changed. 942: and
/// whether its holder is older than the running doz (the frame's ↻, at most this interval after a daemon restart).
private func fetchFrameReference(store: DozableStore, sandbox: String) {
    let session = outputLock.withLock { frameSession }
    guard !session.isEmpty else { return }
    DispatchQueue.global().async {
        guard let (input, holder) = readReference(store: store, sandbox: sandbox, session: session) else { return }
        let (changed, behindChanged): (Bool, Bool) = outputLock.withLock {
            guard frameSession == session else { return (false, false) }
            let folder = input.folder.map { DisplayPath.tilde($0) }
            let moved = folder != frameFolder || holder?.behind != frameHolder?.behind
            let other = holder != frameHolder
            frameRef = input
            frameFolder = folder
            frameHolder = holder
            return (moved, other)
        }
        if changed { refreshFrame() }
        if behindChanged { noticeBehind() }
        if outputLock.withLock({ menuOpen && (menuCopy != nil || behindChanged) }) { drawMenu() }
    }
}

/// 855: copy one reference from the attach client: this Mac's pasteboard in its own terminal, else OSC 52 to this terminal
/// (over ssh, or inside a doz session — the outer daemon's bridge takes it). The frame says what was done (a toast), or
/// the bottom row when there is no frame.
private func copyReference(_ kind: SessionReference.Kind, _ text: String) {
    let route = CopyOut.route(environment: ProcessInfo.processInfo.environment, terminal: isatty(STDOUT_FILENO) != 0)
    let outcome = CopyOut.copy(text, route: route) { bytes in
        outputLock.withLock { outerRestored ? false : UnixSocket.writeAll(STDOUT_FILENO, Data(bytes)) }
    }
    let words: String
    switch outcome {
    case .copied: words = "copied — \(kind.label)"
    case .sent: words = "sent to your terminal's clipboard — \(kind.label)"
    default: words = outcome.words
    }
    showNotice(BridgeNotice("copy", words))
}

/// The frame's words changed (an attach answer, the mode, the oversize note): drawn again — now when the cursor is
/// known, else after the terminal says where it is.
private func refreshFrame() {
    let size = terminalSize()
    outputLock.withLock {
        guard var f = frameFilter, !outerRestored, panel == nil, !menuOpen else { return }
        f.lines = frameLinesLocked(size)
        let out = f.markDirty()
        frameFilter = f
        if !out.isEmpty { UnixSocket.writeAll(STDOUT_FILENO, Data(out)) }
        if f.needsCursor { scheduleCursorAskLocked() }
    }
}

/// The terminal changed size, or the theme changed: the frame follows (or goes, under `TerminalFrame.minimumRows`, and
/// comes back) — one row, or two from `TerminalFrame.twoLineRows` with the neutral theme (840).
private func frameResized() {
    guard frameWanted else { return }
    let size = terminalSize()
    let on = TerminalFrame.active(wanted: true, stdinTTY: rawMode, stdoutTTY: isatty(STDOUT_FILENO) != 0, rows: Int(size.rows))
    outputLock.withLock {
        guard !outerRestored else { return }
        if !on {
            if frameFilter != nil { UnixSocket.writeAll(STDOUT_FILENO, Data("\u{1B}7\u{1B}[r\u{1B}8".utf8)) }
            frameFilter = nil
            return
        }
        let reserved = max(1, frameReservedFor(rows: Int(size.rows)))
        var f = frameFilter ?? TerminalFrameFilter(rows: Int(size.rows), reserved: reserved)
        if panel != nil || menuOpen || heldOutput != nil {
            // Drawn when the program's screen comes back (its snapshot starts with a reset: the region and the frame).
            f = TerminalFrameFilter(rows: Int(size.rows), reserved: reserved, lines: frameLinesLocked(size))
            if panel != nil, !menuOpen {
                // 840: the not-running panel keeps the frame: the region set for its rows now (the panel is drawn again next).
                UnixSocket.writeAll(STDOUT_FILENO, Data(("\u{1B}7" + String(decoding: f.regionBytes(), as: UTF8.self) + "\u{1B}8").utf8))
            }
        } else {
            let lines = frameLinesLocked(size)
            // 843: a SIGWINCH that changes nothing — the same rows, the same frame (a terminal sends one on a focus or
            // layout change) — writes nothing: no region reset, no redraw.
            if frameFilter != nil, f.rows == Int(size.rows), f.reserved == reserved, f.lines == lines { return }
            f.lines = lines
            UnixSocket.writeAll(STDOUT_FILENO, Data(f.resized(rows: Int(size.rows), reserved: reserved)))
        }
        frameFilter = f
    }
    startSpinner()                                      // 859: the frame is back while working: so is the spinner
}

/// Ask the terminal where its cursor is, soon (once): the frame waits for a known position. Under `outputLock`.
private func scheduleCursorAskLocked() {
    guard !cursorAskScheduled else { return }
    cursorAskScheduled = true
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { askCursor() }
}

/// DSR 6 (`CSI 6n`): the program's bytes are held until the answer (`frameCursorReply`) or half a second.
private func askCursor() {
    outputLock.lock(); defer { outputLock.unlock() }
    cursorAskScheduled = false
    guard let f = frameFilter, f.needsCursor, heldOutput == nil, panel == nil, !menuOpen, !outerRestored, rawMode else { return }
    UnixSocket.writeAll(STDOUT_FILENO, Data("\u{1B}[6n".utf8))
    cursorAsks.append(true)
    heldOutput = []
    cursorAskGeneration += 1
    let gen = cursorAskGeneration
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
        outputLock.withLock {
            guard cursorAskGeneration == gen, let held = heldOutput else { return }
            // No answer: the question is forgotten, and from now on the frame is drawn with DECSC/DECRC even while the
            // program's saved cursor is in use (a frame drawn beats a perfect saved cursor); the bytes go on.
            heldOutput = nil
            if let i = cursorAsks.lastIndex(of: true) { cursorAsks.remove(at: i) }
            frameFilter?.saveRestoreFallback = true
            if !outerRestored { emitSessionLocked(held) }
            if var f = frameFilter, !outerRestored, panel == nil, !menuOpen {
                let out = f.flush()
                frameFilter = f
                if !out.isEmpty { UnixSocket.writeAll(STDOUT_FILENO, Data(out)) }
            }
        }
    }
}

/// The next cursor-position answer in order: the client's own (taken) or the program's (passed on to it).
private func nextCursorAnswerIsOurs() -> Bool {
    outputLock.withLock { cursorAsks.isEmpty ? false : cursorAsks.removeFirst() }
}
/// Any question out — the program's too: their answers are read (and passed on) so the order stays true.
private func expectingCursorAnswer() -> Bool { outputLock.withLock { !cursorAsks.isEmpty } }

/// The terminal said where the cursor is: the frame drawn there, then the program's held bytes.
private func frameCursorReply(row: Int, col: Int) {
    outputLock.withLock {
        guard let held = heldOutput else { return }               // too late: given up already
        heldOutput = nil
        guard !outerRestored else { return }
        if var f = frameFilter, panel == nil, !menuOpen {
            let out = f.draw(atReportedRow: row, col: col)
            frameFilter = f
            if !out.isEmpty { UnixSocket.writeAll(STDOUT_FILENO, Data(out)) }
        }
        emitSessionLocked(held)
    }
}

/// A key typed while watching: nothing reaches the program, and the read-only hint is shown again (at most every 3 s) —
/// on the frame's row in place of the mode for 3 s, or with the frame off over the bottom row (the menu's style).
private func watchKeyTyped(session: String) {
    let due: Bool = outputLock.withLock {
        guard Date().timeIntervalSince(lastWatchNotice) >= watchHintInterval else { return false }
        lastWatchNotice = Date()
        return true
    }
    guard due else { return }
    if frameShowing() {
        let gen: Int = outputLock.withLock {
            frameFlash = "read-only — " + (frameKey.map { "\($0) c to take control" } ?? "watching")
            frameFlashGeneration += 1
            return frameFlashGeneration
        }
        refreshFrame()
        // 840: the warning — its words and, on the two-line frame, the border segment above them — for the same 3 s.
        DispatchQueue.global().asyncAfter(deadline: .now() + TerminalFrame.flashSeconds) {
            let current: Bool = outputLock.withLock {
                guard frameFlashGeneration == gen else { return false }
                frameFlash = nil
                return true
            }
            if current { refreshFrame() }
        }
    } else {
        showNotice(BridgeNotice("watching", TerminalFrame.watchingLine(session: session, key: frameKey,
                                                                       oversize: outputLock.withLock { frameOversize })))
    }
}

/// A watcher learns its session's own size (once per attach and at each resize) — for the oversize note.
private func checkWatchedSize(store: DozableStore, sandbox: String, session: String) {
    DispatchQueue.global().async {
        var size: TermSize?
        if let m = try? HostClient.request(oneSessionRequest(sandbox, session), store: store, autostart: false), m.ok == true,
           let rows = try? m.result?.decode([SessionRow].self), let row = rows.first(where: { $0.name == session && $0.saved != true }),
           let c = row.cols, let r = row.rows { size = TermSize(cols: c, rows: r) }
        outputLock.withLock { watchedSize = size }
        updateOversize()
    }
}

private func updateOversize() {
    let note: String? = outputLock.withLock {
        TerminalFrame.oversize(session: watchedSize, terminal: terminalSize(), reserved: frameFilter?.reserved ?? 0)
    }
    let changed: Bool = outputLock.withLock { defer { frameOversize = note }; return frameOversize != note }
    if changed { refreshFrame() }
}

// MARK: 599 (594.B4) — the terminal's title (`ui.terminal_title`), under `outputLock`

nonisolated(unsafe) private var titleTemplate: String?
nonisolated(unsafe) private var titleFilter: TitleFilter?
nonisolated(unsafe) private var titlePushed = false
nonisolated(unsafe) private var titleVars: (sandbox: String, session: String, image: String?, phase: String?) = ("", "", nil, nil)

/// Set the terminal's title from the template (the first time, the terminal's own is pushed first:
/// `CSI 22;0 t` — popped on every way out).
private func setTitle(session: String? = nil, image: String? = nil, phase: String? = nil) {
    outputLock.lock(); defer { outputLock.unlock() }
    guard let t = titleTemplate, !outerRestored else { return }
    if let session { titleVars.session = session }
    if let image { titleVars.image = image }
    if let phase { titleVars.phase = phase }
    var s = ""
    if !titlePushed { s += "\u{1B}[22;0t"; titlePushed = true }
    // 859: "● waiting · " in front while the session waits on you (`ui.attention_title`).
    let title = attentionSignals.title(TerminalTitle.render(t, sandbox: titleVars.sandbox, session: titleVars.session, image: titleVars.image,
                                                            phase: titleVars.phase), attention: frameAttention)
    s += "\u{1B}]2;" + AttentionSignals.clean(title) + "\u{07}"
    UnixSocket.writeAll(STDOUT_FILENO, Data(s.utf8))
}

// MARK: 599 (594.B4), 824 — the Ctrl-] menu: a panel that grows up from the bottom (`MenuPanel`), or the one-line menu
// where no panel fits

/// Guarded by `outputLock` (it gates the session's bytes).
nonisolated(unsafe) private var menuOpen = false
/// The live sessions the one-line menu's `s` listed (nil: the main line).
nonisolated(unsafe) private var menuSessions: [String]?
/// A session the menu switched to — the main loop reattaches there (under `socketLock`).
nonisolated(unsafe) private var switchTarget: String?
nonisolated(unsafe) private var pendingNotices: [BridgeNotice] = []
/// 824: the panel's state, under `outputLock` — drawn as the one-line menu (nothing fits), the sessions listed when it
/// opened, the chosen row, a confirmation, an action's note, the height it was drawn at (it never shrinks while open), its
/// top row, each draw's number (an opening step for an older draw is skipped), an action under way, each key's number
/// (the 30 s close), and the place this client attaches in.
nonisolated(unsafe) private var menuAsLine = false
nonisolated(unsafe) private var menuEntries: [MenuPanel.Entry] = []
nonisolated(unsafe) private var menuChosen = 0
nonisolated(unsafe) private var menuConfirm: MenuPanel.Confirm?
nonisolated(unsafe) private var menuNote: String?
nonisolated(unsafe) private var menuHeight = 0
nonisolated(unsafe) private var menuTop: Int?
nonisolated(unsafe) private var menuDrawGeneration = 0
nonisolated(unsafe) private var menuBusy = false
nonisolated(unsafe) private var menuKeyGeneration = 0
nonisolated(unsafe) private var attachPlace = ""
/// Nobody at the keyboard this long: the menu closes by itself (each key starts it again).
private let menuIdleClose: TimeInterval = 30

/// 824: the menu's restart of a SANDBOX's session — its attach ends with the program, then follows the new one (a session
/// on this Mac is followed by the daemon). Under `socketLock`.
private enum RestartFollow { case none, pending, done, failed }
nonisolated(unsafe) private var restartFollow = RestartFollow.none

/// 823: the menu's line — `w watch` or `c control`, and with the frame off the mode first (it is said somewhere).
private var menuLine: String {
    let w = isWatching()
    let mode = frameShowing() ? "" : TerminalFrame.modeWords(w ? .watch : .control) + " · "
    return mode + "d detach · n next · p prev · s sessions · " + (AttachClient.pickerCommand != nil ? "a all · " : "")
        + (w ? "c control" : "w watch") + " · Esc back"
}

/// 899: the menu's `a` asked for the session picker — the attach ends and `doz attach` is run again with where to come
/// back to (`pickerExec`). Under `outputLock`.
nonisolated(unsafe) private var pickerAsked = false

/// 899: replace this process with the session picker, told how to come back here (the session now, its place and mode).
/// Returns only when it could not be started (the detach then ends as usual).
private func pickerExec(sandbox: String) {
    guard outputLock.withLock({ pickerAsked }), let base = AttachClient.pickerCommand,
          let session = attachedSession?.session else { return }
    let argv = base + ["--back-place", sandbox, "--back-session", session] + (isWatching() ? ["--back-watch"] : [])
    var cargs = argv.map { strdup($0) } + [nil]
    execv(HostLauncher.executablePath, &cargs)
}

private func menuIsOpen() -> Bool { outputLock.withLock { menuOpen } }

private func openMenu(store: DozableStore, sandbox: String, copyAt: Int? = nil, confirm: MenuPanel.Confirm? = nil) {
    let current = attachedSession?.session
    // Open at once (the program's bytes held from here); the sessions are asked for off the keyboard's path, and the
    // panel is drawn when they come — unless it was closed or detached meanwhile.
    let mine: Int = outputLock.withLock {
        menuOpen = true; menuSessions = nil; menuAsLine = false
        menuEntries = []
        menuChosen = 0
        // 942: a click on the frame's ↻ opens it at the restart question (answered y, or n/Esc back) — never a restart by itself.
        menuConfirm = confirm; menuNote = nil; menuHeight = 0; menuTop = nil; menuBusy = false; menuChooser = nil
        menuCopy = copyAt
        menuOpenGeneration += 1
        return menuOpenGeneration
    }
    socketLock.lock(); overlayGeneration += 1; socketLock.unlock()
    menuKeyed()
    // 855: the copy choices are made from the session's reference — read again now (its folder may have moved).
    fetchFrameReference(store: store, sandbox: sandbox)
    DispatchQueue.global().async {
        let entries = MenuPanel.ordered(liveSessionRows(store: store, sandbox: sandbox).map(MenuPanel.Entry.init), here: current ?? "")
        let still: Bool = outputLock.withLock {
            guard menuOpen, menuOpenGeneration == mine else { return false }
            menuEntries = entries
            menuChosen = entries.firstIndex { $0.name == current } ?? 0
            return true
        }
        if still { drawMenu(reveal: true) }
    }
}
/// Each opening's number: a list that comes back for an older opening is not drawn. Under `outputLock`.
nonisolated(unsafe) private var menuOpenGeneration = 0
/// The terminal's rows when the panel was last drawn. Under `outputLock`.
nonisolated(unsafe) private var menuTermRows = 0

/// A key at the menu (or its opening): it closes 30 s after the last one (the screen is held while it shows).
private func menuKeyed() {
    let mine: Int = outputLock.withLock { menuKeyGeneration += 1; return menuKeyGeneration }
    DispatchQueue.global().asyncAfter(deadline: .now() + menuIdleClose) {
        if outputLock.withLock({ menuOpen && menuKeyGeneration == mine }) { closeMenu() }
    }
}

/// The panel's model now. Under `outputLock`.
private func menuModelLocked() -> MenuPanel.Model {
    let session = attachedSession?.session ?? frameSession
    return MenuPanel.Model(session: session, place: MenuPanel.place(sandbox: attachPlace, current: menuEntries.first { $0.name == session }),
                           listTitle: MenuPanel.listTitle(sandbox: attachPlace), sessions: menuEntries, chosen: menuChosen,
                           watching: socketLock.withLock { watching }, canKeep: MacPlace.isPlace(attachPlace), canPick: AttachClient.pickerCommand != nil, confirm: menuConfirm,
                           note: menuNote, key: frameKey ?? "Ctrl-]", chooser: menuChooser, theme: frameTheme, framePlace: framePlace, frameWords: frameWordsLocked(),
                           border: menuChooser != nil ? menuBorder : frameBorder, preview: menuPreview, copy: menuCopy,
                           copies: frameRef.map { SessionReference.all($0).map { MenuPanel.Copy($0.kind, $0.text) } } ?? [],
                           attachBehind: attachBehindLocked(), thisVersion: DozableCommand.version)
}
/// 825: the frame theme chooser's chosen row (nil: not open). Under `outputLock`.
nonisolated(unsafe) private var menuChooser: Int?
/// 859: the state the chooser's samples show (←/→). Under `outputLock`.
nonisolated(unsafe) private var menuPreview = MenuPanel.PreviewState.now
/// 825: the panel as last drawn (its hit map) and its own top row (`menuTop` may be higher: what it clears). Under `outputLock`.
nonisolated(unsafe) private var menuLayout: MenuPanel.Layout?
nonisolated(unsafe) private var menuPanelTop: Int?

// MARK: 825 — the mouse (`ui.terminal_frame_mouse`): the frame's row opens the menu; the panel takes clicks

/// The setting (read once per attach).
nonisolated(unsafe) private var frameMouseOn = true
/// Dozable turned press reporting on for its panel (under `outputLock`): the program's own modes are put back at its close.
nonisolated(unsafe) private var menuMouseForced = false
/// The keyboard thread's mouse state (only that thread touches them).
nonisolated(unsafe) private var mouseScanner = MouseScanner()
nonisolated(unsafe) private var frameMouse = FrameMouse()

/// What puts the program's mouse modes back after the panel's (empty: the panel turned none on). Under `outputLock`.
private func menuMouseRestoreLocked() -> String {
    guard menuMouseForced else { return "" }
    menuMouseForced = false
    return MouseModes.restore(outerModes.dec)
}

/// The frame's mouse indicator now (nil: the setting is off). Under `outputLock`.
private func frameMouseStateLocked() -> TerminalFrame.MouseState? {
    guard frameMouseOn else { return nil }
    return MouseModes.reporting(outerModes.dec) ? .on : .off
}

/// The keyboard's bytes with the mouse reports that are Dozable's taken out: while the menu is open, every report (its
/// clicks); while the frame shows and the program reports the mouse, a press on the frame's row (a left one opens the
/// menu). Everything else is passed on as it came. Returns the bytes left, whether the menu should open, and whether a
/// click detached.
private func takeMouse(_ bytes: [UInt8], store: DozableStore, sandbox: String) -> (rest: [UInt8], press: MouseReport?, detach: Bool) {
    let (menu, programReports, frame, notRunning, dec): (Bool, Bool, Bool, Bool, Set<Int>) = outputLock.withLock {
        (menuOpen && menuMouseForced, MouseModes.reporting(outerModes.dec), frameFilter != nil, panel != nil, outerModes.dec)
    }
    let active = frameMouseOn && (menu || (frame && programReports && !notRunning))
    guard active else {
        // Not scanning: anything held from a cut report goes on first.
        let held = mouseScanner.holding
        mouseScanner = MouseScanner()
        frameMouse = FrameMouse()
        return (held + bytes, nil, false)
    }
    mouseScanner.utf8 = !menu && dec.contains(1005)
    mouseScanner.urxvt = !menu && dec.contains(1015)
    let items = mouseScanner.feed(bytes)
    if menu {
        frameMouse = FrameMouse()                      // a frame-row press that opened it is over
        var rest: [UInt8] = []
        for item in items {
            switch item {
            case .bytes(let b): rest += b
            case .report(let r): if menuMouse(r, store: store, sandbox: sandbox) { return (rest, nil, true) }
            }
        }
        return (rest, nil, false)
    }
    var rest: [UInt8] = []
    var press: MouseReport?
    let rows = Int(terminalSize().rows)
    let reserved = outputLock.withLock { frameFilter?.reserved ?? 1 }
    for o in frameMouse.handle(items, frameRow: rows, firstFrameRow: rows - reserved + 1) {
        switch o {
        case .forward(let b): rest += b
        case .press(let r): press = r
        }
    }
    return (rest, press, false)
}

/// 855: a left press on the frame: on the session's name or its folder (the info row — the terminal's last), the copy
/// choices open (the folder chosen for the folder); with Option or Shift held — where the terminal passes them — the agent
/// paragraph (the folder, for the folder) is copied at once and the frame says so. Anywhere else the menu opens, as before.
private func framePress(_ r: MouseReport, store: DozableStore, sandbox: String) {
    let size = terminalSize()
    let (target, ref): (TerminalFrame.Target?, SessionReference.Input?) = outputLock.withLock {
        guard r.row == Int(size.rows), frameFilter != nil else { return (nil, frameRef) }
        let mode: TerminalFrame.Mode = socketLock.withLock { watching } ? .watch : .control
        let t = TerminalFrame.hit(frameWordsLocked(), mode: mode, cols: Int(size.cols), depth: frameDepth(),
                                  key: frameKey, oversize: mode == .watch ? frameOversize : nil, flash: frameFlash, theme: frameTheme,
                                  mouse: frameMouseStateLocked(), col: r.col)
        return (frameToast == nil ? t : nil, frameRef)
    }
    guard let target else { openMenu(store: store, sandbox: sandbox); return }
    // 942: the update mark — the restart question when the session's holder is behind; else (only this attach is) the menu,
    // whose ↻ line says to attach again.
    if target == .update {
        let holderBehind = outputLock.withLock { frameHolder?.behind == true }
        openMenu(store: store, sandbox: sandbox, confirm: holderBehind ? .restart : nil)
        return
    }
    let kind: SessionReference.Kind = target == .folder ? .folder : .agent
    if r.shift || r.meta, let ref, let text = SessionReference.text(kind, ref) {
        copyReference(kind, text)
        return
    }
    let at = ref.map { SessionReference.all($0).firstIndex { $0.kind == kind } ?? 0 } ?? 0
    openMenu(store: store, sandbox: sandbox, copyAt: at)
}

/// A mouse report while the menu is open: a click on the panel acts as its row or key, a click above it closes it, the
/// wheel moves the choice. Releases and motion do nothing. True: detach.
private func menuMouse(_ r: MouseReport, store: DozableStore, sandbox: String) -> Bool {
    guard !r.released, !r.motion else { return false }
    let (layout, top, asLine, m): (MenuPanel.Layout?, Int?, Bool, MenuPanel.Model) = outputLock.withLock {
        (menuLayout, menuPanelTop, menuAsLine, menuModelLocked())
    }
    let rows = Int(terminalSize().rows)
    if asLine {
        if r.press, r.row < rows { closeMenu() }
        return false
    }
    guard let layout, let top else { return false }
    if r.row < top {
        if r.press { closeMenu() }
        return false
    }
    let action: MenuPanel.Action
    if r.wheel {
        action = r.wheelUp ? MenuPanel.action(.up, m) : r.wheelDown ? MenuPanel.action(.down, m) : .none
    } else if r.leftPress {
        action = MenuPanel.click(layout, row: r.row - top, col: r.col - 1)
    } else {
        return false
    }
    guard action != .none else { return false }
    menuKeyed()
    return menuPerform(action, m, store: store, sandbox: sandbox)
}

/// 825: the frame is off — how to show it (the chooser's note says so).
private let frameOffNote = "the frame is off: doz attach --frame, or doz config set ui.terminal_frame on"

/// 825: save the chosen frame theme as `doz config set ui.terminal_frame_theme THEME` does (this Mac's doz.toml), use it for
/// this attach's frame at once, and say so — and when the environment overrides the file, that too. 843: the border
/// (`ui.terminal_frame_border`) as the chooser shows it is saved with it, the same way.
private func saveFrameTheme(_ t: TerminalFrame.Theme) {
    let border = outputLock.withLock { menuBorder }
    let what = "frame theme: \(t.rawValue), border \(border ? "on" : "off")"
    var note: String
    do {
        let now = try DozableSettings.load().writing(SettingKey.terminalFrameTheme, .string(t.rawValue))
            .writing(SettingKey.terminalFrameBorder, .string(border ? "on" : "off"))
        note = what + " — saved"
        for key in [SettingKey.terminalFrameTheme, SettingKey.terminalFrameBorder] {
            let r = now.resolve(key)
            if r.source == .env, let env = DozableSettings.definition(key)?.environment {
                note += "; $\(env) overrides it in new attaches (it is \(r.value.plain))"
            }
        }
    } catch let e as SettingsError {
        note = what + " for this attach — not saved: \(e.message)"
    } catch {
        note = what + " for this attach — not saved: \(error.localizedDescription)"
    }
    let size = terminalSize()
    let (showing, before): (Bool, Int) = outputLock.withLock {
        let before = frameFilter?.reserved ?? 0
        frameTheme = t
        frameBorder = border
        // The row is drawn with it when the program's screen comes back (the repaint draws the frame again).
        if var f = frameFilter { f.lines = frameLinesLocked(size); frameFilter = f }
        return (frameFilter != nil, before)
    }
    // 840: neutral's border line takes a second row (and another theme gives it back): the region and the session's size
    // follow at once.
    if showing, before != outputLock.withLock({ frameReservedFor(rows: Int(size.rows)) }) {
        frameResized()
        let fd = currentSocket()
        if fd >= 0, !isWatching() { UnixSocket.writeAll(fd, Data(ClientWire.resize(sessionSizeNow()))) }
        updateOversize()
    }
    if !frameWanted || !showing { note += "; " + frameOffNote }
    outputLock.withLock { menuChooser = nil; menuNote = note }
    drawMenu()
}

/// Draw the menu: the panel over the bottom rows (its bottom border on the frame's row when the frame shows), or — when
/// no panel fits — the one-line menu. `reveal`: it is opening — it grows up from the bottom in four steps (not without
/// colour, with `ui.motion` reduced, or while a countdown runs). Nothing when stdout is not a terminal.
private func drawMenu(reveal: Bool = false) {
    guard rawMode, isatty(STDOUT_FILENO) != 0 else { return }
    let size = terminalSize()
    let depth = NotRunningPanel.depth(colour: Terminal.current.colour)
    let countingDown = currentPanel()?.dueAt != nil
    outputLock.lock()
    guard menuOpen, !outerRestored else { outputLock.unlock(); return }
    let model = menuModelLocked()
    // 825: the panel takes clicks while it is open (presses, SGR) — the program's own mouse modes come back at its close.
    if frameMouseOn, !menuMouseForced { menuMouseForced = true; UnixSocket.writeAll(STDOUT_FILENO, Data(MouseModes.panelOn.utf8)) }
    guard let layout = MenuPanel.layout(model, cols: Int(size.cols), termRows: Int(size.rows), depth: depth, version: DozableCommand.version,
                                        atLeast: menuHeight) else {
        menuAsLine = true; menuHeight = 0; menuTop = nil; menuLayout = nil; menuPanelTop = nil
        outputLock.unlock()
        drawBottomLine("doz: " + menuLine)
        return
    }
    let rows = layout.rows
    menuLayout = layout
    menuPanelTop = MenuPanel.frame(rows, termRows: Int(size.rows)).1
    menuAsLine = false
    menuHeight = rows.count
    menuDrawGeneration += 1
    let gen = menuDrawGeneration
    let steps = reveal && MenuPanel.reveals(depth: depth, motion: motionSetting, countingDown: countingDown)
        ? MenuPanel.revealSteps(rows.count) : [rows.count]
    let termRows = Int(size.rows)
    // Drawn before at another height: a terminal that lost rows moved its lines up, the old panel's top with them — those
    // rows down to the new top are cleared (the program's screen comes back when the menu closes).
    let clearFrom: Int? = menuTop.map { old in old - max(0, menuTermRows - termRows) }
    menuTermRows = termRows
    // The whole panel's top, known before its first step: a detach mid-opening erases from there (the steps' rows are
    // all below it).
    menuTop = min(clearFrom ?? Int.max, MenuPanel.frame(rows, termRows: termRows).1)
    @Sendable func step(_ k: Int) -> String {
        MenuPanel.frame(Array(rows.prefix(k)), termRows: termRows, clearFrom: k == steps[0] ? clearFrom : nil).0
    }
    UnixSocket.writeAll(STDOUT_FILENO, Data(step(steps[0]).utf8))
    outputLock.unlock()
    for (i, k) in steps.enumerated().dropFirst() {
        DispatchQueue.global().asyncAfter(deadline: .now() + MenuPanel.revealInterval * Double(i)) {
            outputLock.withLock {
                guard menuOpen, !outerRestored, menuDrawGeneration == gen else { return }
                UnixSocket.writeAll(STDOUT_FILENO, Data(step(k).utf8))
            }
        }
    }
}

/// Close the menu: a clean redraw from deckhold's snapshot (and any notice that came meanwhile). Under the not-running
/// panel there is no program to snapshot: the menu's rows are cleared and that panel drawn again.
private func closeMenu(repaint: Bool = true) {
    let (notices, top): ([BridgeNotice], Int?) = outputLock.withLock {
        let top = menuTop
        menuOpen = false
        menuSessions = nil
        menuConfirm = nil; menuNote = nil; menuHeight = 0; menuTop = nil; menuAsLine = false; menuChooser = nil
        menuCopy = nil
        menuLayout = nil; menuPanelTop = nil
        let mouse = menuMouseRestoreLocked()
        if !mouse.isEmpty, !outerRestored { UnixSocket.writeAll(STDOUT_FILENO, Data(mouse.utf8)) }
        menuDrawGeneration += 1
        defer { pendingNotices = [] }
        return (pendingNotices, top)
    }
    socketLock.lock(); overlayGeneration += 1; socketLock.unlock()
    if repaint {
        if panelShowing() {
            if let top, rawMode, isatty(STDOUT_FILENO) != 0 {
                outputLock.withLock { if !outerRestored { UnixSocket.writeAll(STDOUT_FILENO, Data("\u{1B}7\u{1B}[\(top);1H\u{1B}[J\u{1B}8".utf8)) } }
            }
            drawPanel()
        } else {
            requestRepaint()
        }
    }
    if !notices.isEmpty {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { for n in notices { showNotice(n) } }
    }
}

/// The session is over, or this terminal detaches, while the menu's panel shows: its rows cleared (the terminal is put
/// back next), never left drawn under the shell's prompt.
private func eraseMenuForEnd() {
    outputLock.withLock {
        guard menuOpen else { return }
        // Closed first, whatever was drawn: an opening step or a list still on its way draws nothing after this.
        menuOpen = false
        menuDrawGeneration += 1
        menuOpenGeneration += 1
        menuLayout = nil; menuPanelTop = nil
        // 851: the program's mouse modes are NOT put back on the way out (the terminal's restore follows at once and turns
        // every mode off): turning its any-motion reporting on for a moment let a mouse move reach the shell as text.
        menuMouseForced = false
        guard !outerRestored, let top = menuTop else { return }
        menuTop = nil
        UnixSocket.writeAll(STDOUT_FILENO, Data("\u{1B}7\u{1B}[\(top);1H\u{1B}[J\u{1B}8".utf8))
    }
}

/// The live sessions of `sandbox`, in the guest's order (empty when they cannot be read).
private func liveSessionRows(store: DozableStore, sandbox: String) -> [SessionRow] {
    guard let m = try? HostClient.request(HostRequest(.sessions, name: sandbox), store: store, autostart: false),
          m.ok == true, let rows = try? m.result?.decode([SessionRow].self) else { return [] }
    return rows.filter { !$0.ended && $0.saved != true }
}
private func liveSessions(store: DozableStore, sandbox: String) -> [String] { liveSessionRows(store: store, sandbox: sandbox).map(\.name) }

/// Reattach this client to `target` (the main loop does, once the current connection is closed).
private func switchSession(to target: String) {
    socketLock.lock(); switchTarget = target; let fd = socketFD; socketLock.unlock()
    closeMenu(repaint: false)                          // the new session's snapshot is the redraw
    if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR) }
}

private func takeSwitch() -> String? {
    socketLock.lock(); defer { socketLock.unlock() }
    let t = switchTarget
    switchTarget = nil
    return t
}

/// A key at the menu. True: detach.
private func menuKey(_ bytes: [UInt8], store: DozableStore, sandbox: String) -> Bool {
    if outputLock.withLock({ menuAsLine }) { return menuLineKey(bytes, store: store, sandbox: sandbox) }
    let key = MenuPanel.decode(bytes)
    if key == .release { return false }
    menuKeyed()
    let m = outputLock.withLock { menuModelLocked() }
    return menuPerform(MenuPanel.action(key, m), m, store: store, sandbox: sandbox)
}

/// 825: what a menu action does — a key's, or a click's (the same action). True: detach.
private func menuPerform(_ action: MenuPanel.Action, _ m: MenuPanel.Model, store: DozableStore, sandbox: String) -> Bool {
    switch action {
    case .none:
        break                                          // 824: an unknown key leaves the panel as it is
    case .move(let i):
        outputLock.withLock { menuChosen = i }
        drawMenu()
    case .switchTo(let i):
        let target = m.sessions[i].name
        if target == m.session { closeMenu() } else { switchSession(to: target) }
    case .next, .previous:
        let all = liveSessions(store: store, sandbox: sandbox)
        guard all.count > 1, let at = all.firstIndex(where: { $0 == m.session }) ?? (all.isEmpty ? nil : 0) else {
            outputLock.withLock { menuNote = MacPlace.isPlace(sandbox) ? "no other session on this Mac" : "no other session in \(sandbox)" }
            drawMenu()
            return false
        }
        switchSession(to: all[(at + (action == .next ? 1 : all.count - 1)) % all.count])
    case .watch, .control:
        // 823: the same session again, in the other mode (the reattach path n/p/s use).
        socketLock.withLock { watching = !watching }
        switchSession(to: m.session)
    case .ask(let k):
        outputLock.withLock { menuConfirm = k; menuNote = nil }
        drawMenu()
    case .cancel:
        outputLock.withLock { menuConfirm = nil }
        drawMenu()
    case .confirm(let k):
        menuAction(k == .restart ? .restart : .end, store: store, sandbox: sandbox, session: m.session, thenLeave: k == .quit,
                   thenForget: k == .quit && m.current.held)
    case .keep(let on):
        menuAction(on ? .keep : .unkeep, store: store, sandbox: sandbox, session: m.session)
    case .detach:
        return true
    case .picker:
        outputLock.withLock { pickerAsked = true }
        return true
    case .close:
        closeMenu()
    case .themes:
        let off = !frameShowing()
        outputLock.withLock {
            menuChooser = TerminalFrame.Theme.allCases.firstIndex(of: frameTheme) ?? 0
            menuPreview = .now
            menuBorder = frameBorder
            menuConfirm = nil
            menuNote = off ? frameOffNote : nil
        }
        drawMenu()
    case .chooseTheme(let i):
        outputLock.withLock { menuChooser = i }
        drawMenu()                                     // the samples are the live preview (the frame's row is under the panel)
    case .saveTheme(let t):
        saveFrameTheme(t)
    case .toggleBorder:
        outputLock.withLock { menuBorder.toggle() }
        drawMenu()                                     // the samples show it (saved with Enter)
    case .previewState(let p):
        outputLock.withLock { menuPreview = p }
        drawMenu()                                     // 859: the samples in that state (nothing saved)
    case .closeThemes:
        outputLock.withLock { menuChooser = nil; menuNote = nil }
        drawMenu()
    case .copies:
        outputLock.withLock { menuCopy = 0; menuConfirm = nil; menuChooser = nil; menuNote = nil }
        drawMenu()
    case .chooseCopy(let i):
        outputLock.withLock { menuCopy = i }
        drawMenu()
    case .copyOut(let i):
        guard m.copies.indices.contains(i) else { break }
        let c = m.copies[i]
        closeMenu()
        copyReference(c.kind, c.text)
    case .closeCopies:
        outputLock.withLock { menuCopy = nil; menuNote = nil }
        drawMenu()
    case .continueProgram:
        menuContinue(store: store, sandbox: sandbox, session: m.session)
    }
    return false
}

/// 865: the panel's `z` — exactly `doz sessions fg PLACE SESSION` (`session-fg`), over its own connection. Done: the panel
/// closes and a notice says so; refused: the panel's note says why (a session stopped for git names `doz sessions resume`).
private func menuContinue(store: DozableStore, sandbox: String, session: String) {
    let mine: Bool = outputLock.withLock {
        if menuBusy { return false }
        menuBusy = true; menuConfirm = nil; menuNote = "continuing…"
        return true
    }
    guard mine else { return }
    drawMenu()
    DispatchQueue.global().async {
        defer { outputLock.withLock { menuBusy = false } }
        var r = HostRequest(.sessionFg, name: sandbox)
        r.session = session
        var why: String?
        var program = session
        do {
            let m = try HostClient.request(r, store: store, autostart: false)
            if m.ok != true { why = "continue refused: \(m.error?.message ?? "no answer")" }
            else if let got = try? m.result?.decode(SessionContinued.self) { program = got.program }
        } catch {
            why = "continue failed: \(error.localizedDescription)"
        }
        if let why {
            outputLock.withLock { menuNote = why }
            drawMenu()
            return
        }
        closeMenu()
        showNotice(BridgeNotice("continued", "\(program) continued (what fg would do)"))
    }
}

/// 824: the menu's restart, end or keep — exactly the HostOp of `doz sessions restart` / `end` / `keep` / `unkeep`, over
/// its own connection, one at a time. A restart or an end that is done closes the menu (the next program's screen, or the
/// not-running panel, takes over); a keep shows the list again with its new state; a refusal is the panel's note.
/// 828: the menu's quit — the program ended, then the terminal leaves (set by the attach loop: its detach).
nonisolated(unsafe) private var menuQuitLeave: (@Sendable () -> Void)?
nonisolated(unsafe) private var menuQuitting = false
nonisolated(unsafe) private var menuForgot = false

private func menuAction(_ step: PanelStep, store: DozableStore, sandbox: String, session: String, thenLeave: Bool = false,
                        thenForget: Bool = false) {
    let doing: String
    switch step {
    case .restart, .fresh: doing = "restarting…"
    case .end: doing = "ending…"
    case .keep: doing = "keeping it running…"
    case .unkeep: doing = "no longer keeping it…"
    }
    let mine: Bool = outputLock.withLock {
        if menuBusy { return false }
        menuBusy = true; menuConfirm = nil; menuNote = doing
        return true
    }
    guard mine else { return }
    drawMenu()
    let follow = step == .restart && !MacPlace.isPlace(sandbox)
    if follow { socketLock.withLock { restartFollow = .pending } }
    DispatchQueue.global().async {
        defer { outputLock.withLock { menuBusy = false } }
        var r = PanelStep.request(step, sandbox: sandbox, session: session, size: sessionSizeNow())
        // A watcher never sizes the session: a restart keeps the size it had.
        if isWatching() { r.cols = nil; r.rows = nil }
        var why: String?
        do {
            // 861: Ctrl-] r restarts into this terminal's app when it hands off.
            let m = try AttachHandoff.sendRestart(r) { try HostClient.request($0, store: store, autostart: false) }
            if m.ok != true { why = "\(step.word) refused: \(m.error?.message ?? "no answer")" }
        } catch {
            why = "\(step.word) failed: \(error.localizedDescription)"
        }
        if let why {
            if follow { socketLock.withLock { restartFollow = .failed } }
            outputLock.withLock { menuNote = why }
            drawMenu()
            return
        }
        switch step {
        case .keep, .unkeep:
            let entries = MenuPanel.ordered(liveSessionRows(store: store, sandbox: sandbox).map(MenuPanel.Entry.init),
                                            here: attachedSession?.session ?? "")
            outputLock.withLock {
                let chosenName = menuEntries.indices.contains(menuChosen) ? menuEntries[menuChosen].name : nil
                if !entries.isEmpty { menuEntries = entries }
                menuChosen = menuEntries.firstIndex { $0.name == chosenName } ?? menuChosen
                menuNote = step == .keep ? "kept running: it is restarted whenever it exits" : "no longer kept running: it goes on until it ends"
            }
            drawMenu()
        default:
            if thenLeave, let leave = menuQuitLeave {
                // 828: a held session's quit is an unhold — forgotten (its conversation carried back first), as doz unhold does.
                if thenForget {
                    var f = HostRequest(.sessionForget, name: sandbox)
                    f.sessions = [session]
                    _ = try? HostClient.request(f, store: store, autostart: false)
                    menuForgot = true
                }
                menuQuitting = true; leave(); return
            }   // 828: quit — ended, now back to the shell
            closeMenu()
            // 942: a restart brings its holder up to date — the frame's ↻ goes as soon as its row says so.
            if step == .restart || step == .fresh { fetchFrameReference(store: store, sandbox: sandbox) }
            if follow {
                socketLock.withLock { restartFollow = .done }
                // Its attach normally ended before the answer; a late or missing end is not followed later.
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                    socketLock.withLock { if restartFollow == .done { restartFollow = .none } }
                }
            }
        }
    }
}

/// The session's program ended: was it the menu's restart of a sandbox's session (wait for its answer, at most 30 s)?
/// True: attach to its new program.
private func endedByMenuRestart() -> Bool {
    let deadline = Date().addingTimeInterval(30)
    while true {
        let state = socketLock.withLock { restartFollow }
        switch state {
        case .none: return false
        case .pending where Date() < deadline: usleep(50_000)
        case .done: socketLock.withLock { restartFollow = .none }; return true
        default: socketLock.withLock { restartFollow = .none }; return false
        }
    }
}

/// A key at the one-line menu (no panel fits: today's menu, unchanged). True: detach.
private func menuLineKey(_ bytes: [UInt8], store: DozableStore, sandbox: String) -> Bool {
    let listed: [String]? = outputLock.withLock { menuSessions }
    switch MenuKey.decode(bytes) {
    case .release:
        return false
    case .char("d"), .char("D"):
        return true
    case .char("a") where listed == nil && AttachClient.pickerCommand != nil:
        outputLock.withLock { pickerAsked = true }
        return true
    case .char(let c) where listed == nil && ((c == "w" && !isWatching()) || (c == "c" && isWatching())):
        // 823: the same session again, in the other mode (the reattach path n/p/s use).
        guard let current = attachedSession?.session else { return false }
        socketLock.withLock { watching = c == "w" }
        switchSession(to: current)
    case .char(let c) where listed == nil && (c == "n" || c == "p"):
        let all = liveSessions(store: store, sandbox: sandbox)
        let current = attachedSession?.session
        guard all.count > 1, let at = all.firstIndex(where: { $0 == current }) ?? (all.isEmpty ? nil : 0) else {
            drawBottomLine("doz: no other session in \(sandbox) — " + menuLine)
            return false
        }
        switchSession(to: all[(at + (c == "n" ? 1 : all.count - 1)) % all.count])
    case .char("s") where listed == nil:
        let all = liveSessions(store: store, sandbox: sandbox)
        outputLock.withLock { menuSessions = Array(all.prefix(9)) }
        let current = attachedSession?.session
        let items = all.prefix(9).enumerated().map { "\($0.offset + 1) \($0.element)\($0.element == current ? "*" : "")" }
        drawBottomLine("doz: " + (items.isEmpty ? "no sessions" : items.joined(separator: " · ")) + " — 1–9 switch · Esc back")
    case .char(let c) where listed != nil && c.isNumber:
        let i = (c.wholeNumberValue ?? 0) - 1
        guard let list = listed, list.indices.contains(i) else { return false }
        if list[i] == attachedSession?.session { closeMenu() } else { switchSession(to: list[i]) }
    default:
        closeMenu()                                    // Esc, or any other key: back to the session
    }
    return false
}

// MARK: 599 — a line drawn over the bottom row (a bridge's notice; B4's Ctrl-] menu), removed by a repaint

/// Bumped by every drawing: a repaint scheduled for an older one is skipped.
nonisolated(unsafe) private var overlayGeneration = 0

/// Draw `text` over the bottom row (cursor and attributes saved and restored around it). False when
/// stdout is not a terminal (nothing is drawn).
@discardableResult
private func drawBottomLine(_ text: String) -> Bool {
    guard rawMode, isatty(STDOUT_FILENO) != 0 else { return false }
    let size = terminalSize()
    let width = max(10, Int(size.cols) - 2)
    let shown = text.count > width ? String(text.prefix(width - 1)) + "…" : text
    let pad = String(repeating: " ", count: max(0, Int(size.cols) - shown.count - 1))
    outputLock.lock(); defer { outputLock.unlock() }
    guard !outerRestored else { return false }
    // DECSC, bottom row, clear it, reverse video, DECRC. Written to the terminal, not the session model.
    UnixSocket.writeAll(STDOUT_FILENO, Data("\u{1B}7\u{1B}[\(size.rows);1H\u{1B}[2K\u{1B}[7m \(shown)\(pad)\u{1B}[0m\u{1B}8".utf8))
    return true
}

/// Ask the host for a fresh snapshot of the session's screen (what removes a drawn line). 818: while the not-running
/// panel shows there is no program to snapshot — the panel is drawn again instead.
private func requestRepaint() {
    if panelShowing() { drawPanel(); return }
    let fd = currentSocket()
    if fd >= 0 { UnixSocket.writeAll(fd, Data(ClientWire.repaint)) }
}

// MARK: 818 — the not-running panel (`doz attach` stays when the session's program is not running)

/// What the host last said (nil: a program runs), and the panel's own line (an action's progress or refusal). Under
/// `outputLock`.
nonisolated(unsafe) private var panel: NotRunning?
nonisolated(unsafe) private var panelNote: String?

private func panelShowing() -> Bool { outputLock.withLock { panel != nil } }

// MARK: 819 — the wordmark animates only while someone watches (`Watching`)

/// The terminal's last focus report (nil: none yet — focus reporting is asked for while the panel shows).
nonisolated(unsafe) private var panelFocused: Bool?
/// 819: a restart was refused because its conversation is open in another Claude — `f` starts it fresh.
nonisolated(unsafe) private var panelFreshOffered = false
/// 819: each resize's number and time — its settling redraws, and the animation waits for them.
nonisolated(unsafe) private var resizeGeneration = 0
nonisolated(unsafe) private var lastResize = Date.distantPast
/// This attach has shown a panel before.
nonisolated(unsafe) private var panelEverShown = false
/// The last key typed while the panel shows (or when it first showed).
nonisolated(unsafe) private var panelLastKey = Date()
/// When the animation (re)started (nil: still).
nonisolated(unsafe) private var animationStart: Date?
/// The Mac's state, read at most every 2 s.
nonisolated(unsafe) private var watchedMac: (mac: Watching.Mac, at: Date)?
/// `ui.motion`, read once.
private let motionSetting: String = DozableSettings.load().string(SettingKey.motion) ?? "auto"
/// `ui.wordmark_animation`, read once (820).
private let wordmarkStyleSetting: String = DozableSettings.load().string(SettingKey.wordmarkAnimation) ?? "rotate"

/// The animation's time now (nil: the wordmark stands still).
private func animationTime() -> Double? { outputLock.withLock { animationStart.map { Date().timeIntervalSince($0) } } }

/// Called 10 times a second: start, keep or stop the animation; while it runs, only the wordmark's rows are drawn.
private func animationTick() {
    guard rawMode, isatty(STDOUT_FILENO) != 0, panelShowing() else { return }
    let size = terminalSize()
    let depth = NotRunningPanel.depth(colour: Terminal.current.colour)
    let animatable = (depth == .c256 || depth == .truecolor) && NotRunningPanel.showsWordmark(cols: Int(size.cols), termRows: panelRows(size))
    let now = Date()
    let mac: Watching.Mac = outputLock.withLock {
        if let w = watchedMac, now.timeIntervalSince(w.at) < 2 { return w.mac }
        return Watching.Mac()
    }
    var fresh = mac
    if outputLock.withLock({ watchedMac.map { now.timeIntervalSince($0.at) >= 2 } ?? true }) {
        fresh = Watching.read()
        outputLock.withLock { watchedMac = (fresh, now) }
    }
    let (focused, sinceKey) = outputLock.withLock { (panelFocused, now.timeIntervalSince(panelLastKey)) }
    let counting = currentPanel()?.dueAt != nil
    let on = Watching.animate(motion: motionSetting, animatable: animatable, focused: focused, sinceKey: sinceKey, mac: fresh,
                              countingDown: counting)
    switch Watching.tick(animating: outputLock.withLock { animationStart != nil }, animate: on) {
    case .start, .frame:
        outputLock.withLock { if animationStart == nil { animationStart = now } }
        // Not while a resize settles (its full redraws place the rows).
        if outputLock.withLock({ now.timeIntervalSince(lastResize) < 1.5 }) { return }
        drawWordmarkRows()
    case .still:
        outputLock.withLock { animationStart = nil }
        drawPanel()                                          // one clean, still frame: the word whole
    case .none:
        break
    }
}

/// Only the wordmark's three rows, at the animation's time (never the whole screen: an IDE terminal flickers).
private func drawWordmarkRows() {
    let size = terminalSize()
    let t = animationTime()
    outputLock.lock(); defer { outputLock.unlock() }
    guard !outerRestored, let p = panel, p.dueAt == nil, !menuOpen, let top = panelTop else { return }   // never during a countdown
    let termRows = panelRowsLocked(size)
    let rows = NotRunningPanel.rows(p, note: panelNote, cols: Int(size.cols), termRows: termRows, depth: NotRunningPanel.depth(colour: Terminal.current.colour),
                                    version: DozableCommand.version, countdownFrom: countdownSeen?.from, animation: t, style: wordmarkStyleSetting,
                                    offerFresh: panelFreshOffered)
    guard rows.count > 3 else { return }
    // 840: written over the old rows, as one synchronized frame (an erase first flickered at 10 frames a second).
    var out = NotRunningPanel.syncBegin + "\u{1B}7\u{1B}[0m"
    for i in 1...3 where top + i <= termRows { out += NotRunningPanel.row(top + i, rows[i]) }
    UnixSocket.writeAll(STDOUT_FILENO, Data((out + "\u{1B}[0m\u{1B}8" + NotRunningPanel.syncEnd).utf8))
}
private func currentPanel() -> NotRunning? { outputLock.withLock { panel } }

/// The host's `not-running` notice: the panel, drawn (or drawn again with the new state).
private func showPanel(_ n: NotRunning) {
    let first: Bool = outputLock.withLock { defer { panel = n; panelNote = nil }; return panel == nil }
    if first {
        // The 5-minute key timer starts with this attach's FIRST panel only; after that, only a key resets it (a panel
        // shown again — a program that came and went — is no one at the keyboard).
        outputLock.withLock {
            if !panelEverShown { panelLastKey = Date(); panelEverShown = true }
            panelFocused = nil; animationStart = nil
        }
        // 819: focus reports while the panel shows (the animation freezes when the terminal loses focus).
        if rawMode, isatty(STDOUT_FILENO) != 0 { UnixSocket.writeAll(STDOUT_FILENO, Data("\u{1B}[?1004h".utf8)) }
    }
    drawPanel()
}

/// The panel's line under its keys (an action under way, or the refusal it got).
private func setPanelNote(_ s: String?) {
    let showing: Bool = outputLock.withLock { panelNote = s; return panel != nil }
    if showing { drawPanel() }
}

/// The program runs again (its snapshot is next): the panel goes, both screens cleared under the snapshot.
private func dropPanel() {
    let size = terminalSize()
    let had: Bool = outputLock.withLock {
        defer {
            panel = nil; panelNote = nil; panelTop = nil; animationStart = nil
            // 840: the frame said "ended" under the panel — the program's again from its snapshot (drawn by the filter).
            if var f = frameFilter { f.lines = frameLinesLocked(size); frameFilter = f }
        }
        return panel != nil
    }
    if had, isatty(STDOUT_FILENO) != 0 { UnixSocket.writeAll(STDOUT_FILENO, Data("\u{1B}[?1004l".utf8)) }   // 819: ours off
    if had { clearBothScreens() }
}

/// Draw the panel over the bottom rows (cursor and attributes saved and restored around it). `clear`: the whole screen
/// first (a resize: the rows it was drawn over moved). Nothing when stdout is not a terminal.
private func drawPanel(clear: Bool = false) {
    guard rawMode, isatty(STDOUT_FILENO) != 0 else { return }
    let size = terminalSize()
    outputLock.lock(); defer { outputLock.unlock() }
    guard !outerRestored, let p = panel, !menuOpen else { return }
    // The countdown's bar starts full when this terminal first draws it (each new due time is a new countdown).
    if p.dueAt != countdownSeen?.due { countdownSeen = p.dueAt.map { ($0, Date()) } }
    // 840: the frame stays under the panel, saying "ended" or "crashed" with its exit code — the panel has the rows above it.
    let termRows = panelRowsLocked(size)
    let rows = NotRunningPanel.rows(p, note: panelNote, cols: Int(size.cols), termRows: termRows, depth: NotRunningPanel.depth(colour: Terminal.current.colour),
                                    version: DozableCommand.version, countdownFrom: countdownSeen?.from,
                                    animation: animationStart.map { Date().timeIntervalSince($0) }, style: wordmarkStyleSetting,
                                    offerFresh: panelFreshOffered)
    let (drawn, top) = NotRunningPanel.frame(rows, termRows: termRows, previousTop: clear ? nil : panelTop, clear: clear)
    var out = drawn
    panelTop = top
    if let f = frameFilter {
        // Inside the panel's synchronized frame: the frame's rows drawn after the panel's, before the end of the update.
        let frameRows = String(decoding: TerminalFrameFilter.drawRows(frameLinesLocked(size).suffix(f.reserved).map { $0 }, rows: Int(size.rows)),
                               as: UTF8.self)
        if out.hasSuffix(NotRunningPanel.syncEnd) { out = String(out.dropLast(NotRunningPanel.syncEnd.count)) + frameRows + NotRunningPanel.syncEnd }
        else { out += frameRows }
    }
    UnixSocket.writeAll(STDOUT_FILENO, Data(out.utf8))
}

/// 840: the rows the not-running panel may use — the terminal's, less the frame's (it stays below the panel). Under
/// `outputLock`.
private func panelRowsLocked(_ size: TermSize) -> Int { Int(size.rows) - (frameFilter?.reserved ?? 0) }
private func panelRows(_ size: TermSize) -> Int { outputLock.withLock { panelRowsLocked(size) } }

/// The countdown this terminal is drawing (its due time) and when it first drew it.
nonisolated(unsafe) private var countdownSeen: (due: Date, from: Date)?

nonisolated(unsafe) private var retainedAnimTick: DispatchSourceTimer?
nonisolated(unsafe) private var retainedFolderTick: DispatchSourceTimer?

/// The top row the panel was last drawn from (nil: not drawn since it showed, or the screen was cleared).
nonisolated(unsafe) private var panelTop: Int?

/// A key while the panel shows (`r` restart, `e` end, `k` keep, `d` detach — only those it offers). True: detach.
private func panelKey(_ bytes: [UInt8], store: DozableStore, sandbox: String) -> Bool {
    guard let p = currentPanel() else { return false }
    // A single key (or its CSI-u form) — never a piece of a mouse report or a paste.
    guard bytes.count == 1 || bytes.first == 0x1B, case .char(let c) = MenuKey.decode(bytes) else { return false }
    // 823: a watcher only looks — no restart, end or keep from here (detach still works).
    if isWatching(), c != "d", c != "D" {
        if "rekf".contains(c) { setPanelNote("watching — read-only" + (frameKey.map { ": \($0) c to take control" } ?? "")) }
        return false
    }
    switch (c, p.actions) {
    case ("d", let a) where a.contains("detach"), ("D", let a) where a.contains("detach"):
        return true
    case ("r", let a) where a.contains("restart"):
        panelAction(store: store, sandbox: sandbox, session: p.session, doing: "restarting…", steps: [.restart])
    case ("e", let a) where a.contains("end"):
        panelAction(store: store, sandbox: sandbox, session: p.session, doing: "ending…", steps: [.end])
    case ("f", _) where outputLock.withLock({ panelFreshOffered }):
        outputLock.withLock { panelFreshOffered = false }
        panelAction(store: store, sandbox: sandbox, session: p.session, doing: "starting it fresh (a new conversation)…", steps: [.fresh])
    case ("k", let a) where a.contains("keep"):
        panelAction(store: store, sandbox: sandbox, session: p.session, doing: "keeping it running, then restarting…", steps: [.keep, .restart])
    default:
        break
    }
    return false
}

/// One panel action at a time (a second key while one runs is ignored).
nonisolated(unsafe) private var panelBusy = false

/// Each step is exactly the HostOp its command sends, over its own connection to the daemon: `r` is
/// `doz sessions restart @mac S -d`, `e` is `doz sessions end @mac S --yes`, `k` is `doz sessions keep @mac S` then the
/// restart. A refusal is shown in the panel.
private func panelAction(store: DozableStore, sandbox: String, session: String, doing: String, steps: [PanelStep]) {
    let mine: Bool = outputLock.withLock { if panelBusy { return false }; panelBusy = true; return true }
    guard mine else { return }
    setPanelNote(doing)
    DispatchQueue.global().async {
        defer { outputLock.withLock { panelBusy = false } }
        for step in steps {
            let r = PanelStep.request(step, sandbox: sandbox, session: session, size: TerminalFrame.sessionSize(terminalSize(), reserved: frameReserved()))
            let m: HostMessage
            do { m = try AttachHandoff.sendRestart(r) { try HostClient.request($0, store: store, autostart: false) } } catch {
                setPanelNote("\(step.word) failed: \(error.localizedDescription)")
                return
            }
            guard m.ok == true else {
                let why = m.error?.message ?? "no answer"
                // 819: its conversation is open in another Claude — f starts it with a new one.
                let fresh = step == .restart && why.contains("--fresh")
                outputLock.withLock { panelFreshOffered = fresh }
                setPanelNote("\(step.word) refused: \(why)")
                return
            }
        }
        // The host's next state replaces the note (a restart: the program's screen).
        if steps == [.end] { setPanelNote(nil) }
    }
}

/// 599 (594.B1/B2): what the host did for this session — shown every time: over the bottom row for 3 s
/// (then a repaint), or as a line on stderr when this is not a terminal. 850: with the frame showing, as an orange toast on
/// top of the frame's row (its left part stays), sliding in from the right, gone after 3 s; with the frame off, the bottom row.
private func showNotice(_ n: BridgeNotice) {
    // At the Ctrl-] menu: shown once it closes (never lost, never over the menu).
    let held: Bool = outputLock.withLock { if menuOpen { pendingNotices.append(n) }; return menuOpen }
    if held { return }
    if n.kind != "watching", showToast(n.text) { return }
    socketLock.lock(); overlayGeneration += 1; let mine = overlayGeneration; socketLock.unlock()
    guard drawBottomLine(n.text) else {
        FileHandle.standardError.write(Data("[doz] \(n.text)\n".utf8))
        return
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
        socketLock.lock(); let current = overlayGeneration == mine; socketLock.unlock()
        if current { requestRepaint() }
    }
}

/// 850: the notice as a toast on the frame — false when there is no frame to show it on (or the not-running panel shows).
private func showToast(_ text: String) -> Bool {
    let size = terminalSize()
    let full = TerminalFrame.toastSpan(text, cols: Int(size.cols)).text.count
    let gen: Int? = outputLock.withLock {
        guard frameFilter != nil, panel == nil, !outerRestored else { return nil }
        frameToastGeneration += 1
        frameToast = (text, max(1, full / TerminalFrame.toastFrames))
        return frameToastGeneration
    }
    guard let gen else { return false }
    refreshFrame()
    // It slides in from the right edge, a few columns a frame; then it stays, then the frame's own row comes back.
    for step in 2...TerminalFrame.toastFrames {
        DispatchQueue.global().asyncAfter(deadline: .now() + TerminalFrame.toastFrameInterval * Double(step - 1)) {
            let current: Bool = outputLock.withLock {
                guard frameToastGeneration == gen, frameToast != nil else { return false }
                frameToast?.shown = step == TerminalFrame.toastFrames ? nil : full * step / TerminalFrame.toastFrames
                return true
            }
            if current { refreshFrame() }
        }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + TerminalFrame.toastSeconds) {
        let current: Bool = outputLock.withLock {
            guard frameToastGeneration == gen else { return false }
            frameToast = nil
            return true
        }
        if current { refreshFrame() }
    }
    return true
}

/// 617 (owner: attaching briefly flashed an earlier program's screen): the session's SNAPSHOT leaves the alternate
/// screen, resets and clears the PRIMARY screen and scrollback, then — for a program in the alternate screen — enters
/// it again with CSI ?1049h and paints only the rows that hold text. A terminal whose alternate buffer still holds an
/// earlier program's frame (one that does not clear it on ?1049h, or a reattach where the ?1049l uncovers the other
/// buffer for a moment) showed that frame until the paint. So before a connection's first byte BOTH buffers are
/// cleared: enter the alternate screen and clear it, leave it, clear the primary screen and its scrollback (which the
/// snapshot clears next anyway — nothing a person had is lost that the snapshot would keep). A terminal on stdout only.
public enum AttachScreen {
    public static let clearBoth = "\u{1B}[?1049h\u{1B}[H\u{1B}[2J\u{1B}[?1049l\u{1B}[H\u{1B}[2J\u{1B}[3J"
}

private func clearBothScreens() {
    guard isatty(STDOUT_FILENO) != 0 else { return }
    outputLock.lock(); defer { outputLock.unlock() }
    guard !outerRestored else { return }
    UnixSocket.writeAll(STDOUT_FILENO, Data(AttachScreen.clearBoth.utf8))
}

/// Put the outer terminal back (once): its modes, when stdout is a terminal, then the saved termios.
private func restoreTerminal() {
    outputLock.lock()
    if !outerRestored {
        outerRestored = true
        // 599 (594.B4): and the terminal's own title back (pushed when doz first set one).
        // 819: the panel's focus reports off (a detach while it shows).
        // 825: the panel's mouse modes off first (the program's are then reset with the rest).
        let focusOff = menuMouseRestoreLocked() + (panel != nil ? "\u{1B}[?1004l" : "")
        // 823: the whole screen back and the frame's row cleared — after the modes (the alternate screen left first).
        let frameOff = frameFilter.map { String(decoding: TerminalFrameFilter.restore(rows: Int(terminalSize().rows), reserved: $0.reserved), as: UTF8.self) } ?? ""
        if isatty(STDOUT_FILENO) != 0 { UnixSocket.writeAll(STDOUT_FILENO, Data((focusOff + outerModes.restoreSequence + frameOff + (titlePushed ? "\u{1B}[23;0t" : "")).utf8)) }
    }
    outputLock.unlock()
    restoreTTY()
}

private func restoreTTY() { if rawMode { tcsetattr(STDIN_FILENO, TCSANOW, &savedTermios) } }

/// A notice on stderr (with \r\n: the tty is raw).
private func say(_ s: String) {
    let line = rawMode ? "\r\n" + Style.dim("[doz] \(s)", colour: Terminal.current.colour(fd: STDERR_FILENO)) + "\r\n" : "[doz] \(s)\n"
    FileHandle.standardError.write(Data(line.utf8))
}

/// The last line of an attach: the terminal is put back first, so the line is read in a normal terminal.
private func sayLast(_ s: String) {
    restoreTerminal()
    say(s)
}

private func finish(_ code: Int32) -> Never {
    restoreTerminal()
    exit(code)
}

// MARK: 617 — a RETURNING attach (`doz try`'s "Keep this try?" after it)

/// How an attach ended.
enum AttachEnd: Equatable {
    /// Ctrl-] (or the terminal went away, a signal).
    case detached
    /// The session's program exited with this code.
    case ended(Int32)
    /// No session, the sandbox stopped, or the connection could not be made (the exit code `run` would use).
    case lost(Int32)

    var exitCode: Int32 {
        switch self {
        case .detached: 0
        case .ended(let c), .lost(let c): c
        }
    }
}

/// true while `AttachClient.attach` runs: every way out is RECORDED (once) instead of `exit`, the relay loop is woken
/// (its socket shut down) and the keyboard thread is stopped (the self-pipe) — so the next prompt gets its first key.
nonisolated(unsafe) private var returning = false
nonisolated(unsafe) private var recordedEnd: AttachEnd?
nonisolated(unsafe) private var stopPipe: [Int32] = [-1, -1]
private let endLock = NSLock()

private func takeEnd() -> AttachEnd? { endLock.withLock { recordedEnd } }

/// End the attach: `exit` (doz attach/run/up/new), or — returning — record it and wake both threads.
private func endAttach(_ e: AttachEnd) {
    restoreTerminal()
    guard returning else { exit(e.exitCode) }
    let first: Bool = endLock.withLock {
        guard recordedEnd == nil else { return false }
        recordedEnd = e
        return true
    }
    guard first else { return }
    if stopPipe[1] >= 0 { var b: UInt8 = 1; _ = write(stopPipe[1], &b, 1) }
    let fd = currentSocket()
    if fd >= 0 { shutdown(fd, SHUT_RDWR) }
}

/// The keyboard thread's read: stdin, unless the self-pipe says stop (nil). -1: EOF/error, as `read`.
func stoppableRead(_ buf: inout [UInt8], stop: Int32, input: Int32 = STDIN_FILENO) -> Int? {
    while true {
        var fds = [pollfd(fd: input, events: Int16(POLLIN), revents: 0)]
        if stop >= 0 { fds.append(pollfd(fd: stop, events: Int16(POLLIN), revents: 0)) }
        let n = poll(&fds, nfds_t(fds.count), -1)
        if n < 0 { if errno == EINTR { continue }; return -1 }
        if fds.count > 1, fds[1].revents != 0 { return nil }
        if fds[0].revents != 0 {
            let r = read(input, &buf, buf.count)
            if r < 0 && errno == EINTR { continue }
            return r
        }
    }
}

/// `ctrl-]` → 0x1D, `ctrl-x` → 0x18, `none` → nil.
func parseDetachKey(_ s: String) throws -> UInt8? {
    let t = s.lowercased()
    if t == "none" || t.isEmpty { return nil }
    guard t.hasPrefix("ctrl-"), t.count == 6, let c = t.last?.asciiValue else {
        throw ValidationError("--detach-key: ctrl-<key> (e.g. ctrl-], ctrl-q) or none")
    }
    let upper = c >= 0x61 && c <= 0x7A ? c - 0x20 : c
    guard (0x40...0x5F).contains(upper) else { throw ValidationError("--detach-key: ctrl-<key> (e.g. ctrl-], ctrl-q) or none") }
    return upper & 0x1F
}

func describeKey(_ k: UInt8) -> String {
    let c = Character(UnicodeScalar(k | 0x40))
    return "Ctrl-\(c)"
}

enum AttachClient {
    /// 899: `doz attach`'s own command line for its session picker (the menu's `a`); nil: not offered (`doz run`, `up`, …).
    nonisolated(unsafe) static var pickerCommand: [String]?

    /// Attach to `session` in `sandbox` and relay until it ends or the user detaches. Never returns.
    /// `stay` (818, `doz attach`): a session on this Mac whose program is not running keeps this terminal — the
    /// not-running panel, then its next program — instead of ending it (sent only with a terminal on stdin and stdout).
    /// 823: `frame` — `--frame` (true) / `--no-frame` (false) over `ui.terminal_frame`; `watch` — attach read-only.
    static func run(store: DozableStore, sandbox: String, session: String?, wake: Bool, detachKey: UInt8?, quiet: Bool = false,
                    stay: Bool = false, frame: Bool? = nil, watch: Bool = false) -> Never {
        let e = relay(store: store, sandbox: sandbox, session: session, wake: wake, detachKey: detachKey, quiet: quiet, stay: stay,
                      frame: frame, watch: watch)
        finish(e.exitCode)
    }

    /// 617: the same attach, RETURNING how it ended — with the terminal put back, the signal handlers and timers
    /// gone and the keyboard thread stopped, so the caller can ask its next question (`doz try`).
    static func attach(store: DozableStore, sandbox: String, session: String?, wake: Bool, detachKey: UInt8?, quiet: Bool = false) -> AttachEnd {
        returning = true
        endLock.withLock { recordedEnd = nil }
        var p: [Int32] = [-1, -1]
        if pipe(&p) == 0 { stopPipe = p; for fd in p { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) } }
        let e = relay(store: store, sandbox: sandbox, session: session, wake: wake, detachKey: detachKey, quiet: quiet, stay: false,
                      frame: nil, watch: false)
        // Every way back: the terminal, the signals, the timers, the keyboard thread (the self-pipe stays written).
        restoreTerminal()
        for s in retained { s.cancel() }
        retained.removeAll()
        retainedTimer?.cancel()
        retainedTimer = nil
        retainedPanelTick?.cancel()
        retainedPanelTick = nil
        retainedAnimTick?.cancel()
        retainedAnimTick = nil
        retainedFolderTick?.cancel()
        retainedFolderTick = nil
        retainedWinch?.cancel()
        retainedWinch = nil
        for sig in [SIGTERM, SIGHUP, SIGINT, SIGWINCH] { signal(sig, SIG_DFL) }
        _ = keyboardDone.wait(timeout: .now() + 1)
        if stopPipe[0] >= 0 { close(stopPipe[0]); close(stopPipe[1]) }
        stopPipe = [-1, -1]
        returning = false
        return e
    }

    /// The keyboard thread has left its loop (signalled once).
    private static let keyboardDone = DispatchSemaphore(value: 0)
    nonisolated(unsafe) private static var retainedWinch: DispatchSourceSignal?

    private static func relay(store: DozableStore, sandbox: String, session: String?, wake: Bool, detachKey: UInt8?, quiet: Bool,
                              stay: Bool, frame: Bool?, watch: Bool) -> AttachEnd {
        signal(SIGPIPE, SIG_IGN)
        if isatty(STDIN_FILENO) != 0 {
            tcgetattr(STDIN_FILENO, &savedTermios)
            var raw = savedTermios
            cfmakeraw(&raw)
            tcsetattr(STDIN_FILENO, TCSANOW, &raw)
            rawMode = true
            atexit { restoreTerminal() }
        }
        // 823: watching, and the frame — decided once (the flag over the setting), shown while the terminal has the rows.
        socketLock.withLock { watching = watch }
        frameKey = detachKey.map(describeKey)
        let settings = DozableSettings.load()
        frameWanted = TerminalFrame.wanted(flag: frame, setting: settings.string(SettingKey.terminalFrame))
        outputLock.withLock {
            frameTheme = TerminalFrame.theme(setting: settings.string(SettingKey.terminalFrameTheme))
            frameBorder = settings.string(SettingKey.terminalFrameBorder) != "off"
        }
        frameMouseOn = settings.string(SettingKey.terminalFrameMouse) != "off"
        outputLock.withLock { attentionSignals = AttentionSignals(settings: settings) }
        let startSize = terminalSize()
        winchSizes = WinchSizes(startSize)
        let frameOn = TerminalFrame.active(wanted: frameWanted, stdinTTY: rawMode, stdoutTTY: isatty(STDOUT_FILENO) != 0, rows: Int(startSize.rows))
        outputLock.withLock {
            frameFilter = frameOn ? TerminalFrameFilter(rows: Int(startSize.rows), reserved: max(1, frameReservedFor(rows: Int(startSize.rows)))) : nil
            frameSession = session ?? ""
            framePlace = MacPlace.isPlace(sandbox) ? MacPlace.name : sandbox
            attachPlace = sandbox
            frameRef = nil; frameFolder = nil; menuCopy = nil
            frameOversize = nil
            watchedSize = nil
            cursorAsks = []
            heldOutput = nil
        }
        // Window resizes → RESIZE frames.
        signal(SIGWINCH, SIG_IGN)
        let winch = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .global())
        winch.setEventHandler {
            // 843: a SIGWINCH whose size did not change is nothing to do — no frame, panel or menu redrawn (the panel's
            // redraws clear the whole screen; a terminal that signals on focus or layout changes made them flicker).
            guard winchSizes.changed(terminalSize()) else { return }
            frameResized()                                   // 823: the frame follows the terminal (before the size is sent)
            let fd = currentSocket()
            // 823: a watcher never sizes the session; with the frame, the session gets one row fewer.
            if fd >= 0, !isWatching() { UnixSocket.writeAll(fd, Data(ClientWire.resize(sessionSizeNow()))) }
            if isWatching() {
                updateOversize()
                // No new size, so no snapshot comes by itself: ask for one (it lays the region and the frame again).
                if frameShowing(), !panelShowing() {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { if !menuIsOpen() { requestRepaint() } }
                }
            }
            // 824: the menu's panel, drawn again at the new size (or the one-line menu, when it no longer fits).
            if menuIsOpen() { drawMenu() }
            if panelShowing() {
                // 818/819: the panel, drawn again at the new size — and again as the terminal settles: a terminal
                // re-wraps its old lines on a narrower window on its own time (an IDE's, after a drag, later than 0.2 s:
                // the owner saw the old wide panel wrapped under the new one). Each redraw clears the screen first; a
                // newer resize takes over from an older one's redraws.
                let gen = outputLock.withLock { () -> Int in resizeGeneration += 1; lastResize = Date(); return resizeGeneration }
                drawPanel(clear: true)
                for delay in [0.2, 0.6, 1.2] {
                    DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                        if outputLock.withLock({ resizeGeneration == gen }) { drawPanel(clear: true) }
                    }
                }
            }
        }
        winch.resume()
        retainedWinch = winch
        for sig in [SIGTERM, SIGHUP, SIGINT] where !(sig == SIGINT && rawMode) {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            s.setEventHandler { endAttach(.detached) }
            s.resume()
            retained.append(s)
        }

        // 599 (594.B4): the terminal's title, while attached (a terminal on stdout, a template set).
        if isatty(STDOUT_FILENO) != 0, case .string(let t) = DozableSettings.load().resolve(SettingKey.terminalTitle).value, !t.isEmpty {
            outputLock.withLock {
                titleTemplate = t
                titleFilter = TitleFilter()
                titleVars = (sandbox, session ?? "", nil, nil)
            }
            let tick = DispatchSource.makeTimerSource(queue: .global())
            tick.schedule(deadline: .now() + TerminalTitle.secondsToNextMinute(), repeating: 60)
            tick.setEventHandler { setTitle() }
            tick.resume()
            retainedTimer = tick
        }

        // 818: the panel's countdown (`dueAt`), drawn each second while a kept restart is due.
        let panelTick = DispatchSource.makeTimerSource(queue: .global())
        panelTick.schedule(deadline: .now() + 0.25, repeating: 0.25)   // a countdown's seconds and its bar (818)
        panelTick.setEventHandler { if currentPanel()?.dueAt != nil { drawPanel() } }
        panelTick.resume()
        retainedPanelTick = panelTick
        // 819: the wordmark's animation (only while someone watches; still otherwise).
        let animTick = DispatchSource.makeTimerSource(queue: .global())
        animTick.schedule(deadline: .now() + 0.1, repeating: 0.1)
        animTick.setEventHandler { animationTick() }
        animTick.resume()
        retainedAnimTick = animTick
        // 855: the folder a program on this Mac is in now (a shell that cd's), read again now and then — off the keyboard's path.
        if MacPlace.isPlace(sandbox) {
            let folderTick = DispatchSource.makeTimerSource(queue: .global())
            folderTick.schedule(deadline: .now() + frameFolderInterval, repeating: frameFolderInterval)
            folderTick.setEventHandler { if frameShowing(), !panelShowing() { fetchFrameReference(store: store, sandbox: sandbox) } }
            folderTick.resume()
            retainedFolderTick = folderTick
        }

        @Sendable func detachNow(_ before: [UInt8]) {
            let fd = currentSocket()
            if fd >= 0, !before.isEmpty { UnixSocket.writeAll(fd, Data(before)) }
            eraseMenuForEnd()                                // 824: the menu's panel is not left on the screen
            restoreTerminal()
            pickerExec(sandbox: sandbox)                     // 899: the menu's a — returns only if it could not start
            if !quiet {
                // 594 (W17): the shortest command that reattaches from here.
                let again = attachedSession.map { reattachCommand(sandbox: sandbox, session: $0.session, defaultSession: $0.defaultSession) }
                    ?? "doz attach \(sandbox)\(session.map { " \($0)" } ?? "")"
                if menuQuitting {
                    let s = attachedSession?.session ?? session ?? "the session"
                    say(menuForgot ? "quit and released the hold session \(s) (unhold) — back to your shell" : "ended \(s) — back to your shell")
                }
                else { say(panelShowing() ? "detached (\(again))" : "detached — the session keeps running (\(again))") }
            }
            endAttach(.detached)
        }
        // 828: the menu's quit ends the program, then leaves the same way (from the menu's own thread).
        menuQuitLeave = { detachNow([]) }

        // Keyboard → host, for the whole life of the client. Dropped while disconnected or held.
        // 617: stoppable (poll + the self-pipe) — a returning attach must not leave it waiting for a key.
        let stop = stopPipe[0]
        let done = keyboardDone
        Thread.detachNewThread {
            defer { done.signal() }
            var buf = [UInt8](repeating: 0, count: 4096)
            var scanner = detachKey.map(DetachKeyScanner.init(key:))
            // 599 (594.B4): Ctrl-] opens a one-line menu (a terminal on both ends); a second press detaches.
            let menuAllowed = rawMode && isatty(STDOUT_FILENO) != 0
            var lastPress = Date.distantPast
            var cursorReplies = CursorReplyTaker()
            while true {
                guard let n = stoppableRead(&buf, stop: stop) else { return }
                if n <= 0 {
                    // A terminal that went away: detach. A pipe or file that ran out: stop typing,
                    // keep showing the session until it ends (SIGTERM / Ctrl-C detaches).
                    if rawMode { endAttach(.detached) }
                    return
                }
                var bytes = Array(buf[0..<n])
                // 823: the terminal's answer to the frame's own cursor question is taken out (the program's pass on).
                if frameWanted {
                    let (pass, taken) = cursorReplies.feed(bytes, expecting: expectingCursorAnswer()) { _, _ in nextCursorAnswerIsOurs() }
                    for t in taken { frameCursorReply(row: t.row, col: t.col) }
                    bytes = pass
                    if bytes.isEmpty { continue }
                }
                // 825: the mouse reports that are Dozable's — a press on the frame's row, the open menu's clicks — taken out.
                let mouse = takeMouse(bytes, store: store, sandbox: sandbox)
                if mouse.detach { detachNow([]); return }
                bytes = mouse.rest
                if let p = mouse.press, menuAllowed, !menuIsOpen() { framePress(p, store: store, sandbox: sandbox) }
                if bytes.isEmpty { continue }
                if menuIsOpen() {
                    // At the menu: the detach key (any encoding) detaches; the rest are menu keys.
                    if scanner != nil, case .detach(let before, _) = scanner!.scan(bytes) { detachNow(before); return }
                    if menuKey(bytes, store: store, sandbox: sandbox) { detachNow([]); return }
                    continue
                }
                // 594 (W16): the detach key in every encoding the session may have put the terminal in
                // (legacy byte, kitty CSI-u, modifyOtherKeys) — found on the FIRST press, never forwarded.
                if scanner != nil {
                    switch scanner!.scan(bytes) {
                    case .forward(let b):
                        bytes = b
                    case .detach(let before, let after):
                        guard menuAllowed else { detachNow(before); return }
                        // A quick double press is a plain detach.
                        if Date().timeIntervalSince(lastPress) < 0.5 { detachNow(before); return }
                        lastPress = Date()
                        let fd = currentSocket()
                        if fd >= 0, !before.isEmpty { UnixSocket.writeAll(fd, Data(before)) }
                        openMenu(store: store, sandbox: sandbox)
                        if !after.isEmpty {
                            if case .detach(let b2, _) = scanner!.scan(after) { detachNow(b2); return }
                            if menuKey(after, store: store, sandbox: sandbox) { detachNow([]); return }
                        }
                        continue
                    }
                }
                if bytes.isEmpty { continue }
                // 818: no program runs — the panel's keys; nothing is typed (there is nothing to type to).
                if panelShowing() {
                    // 819: the terminal's focus reports drive the animation; any other input is someone at it.
                    if bytes == [0x1B, 0x5B, 0x49] { outputLock.withLock { panelFocused = true; panelLastKey = Date() }; continue }
                    if bytes == [0x1B, 0x5B, 0x4F] { outputLock.withLock { panelFocused = false }; continue }
                    outputLock.withLock { panelLastKey = Date() }
                    if panelKey(bytes, store: store, sandbox: sandbox) { detachNow([]); return }
                    continue
                }
                outputLock.withLock { panelLastKey = Date() }   // 819: someone is at this terminal (the program's keys too)
                // 823: a watcher's keys never reach the program (the daemon drops them too); a terminal's own reply is no key.
                if isWatching() {
                    if !TerminalReplies.only(Data(bytes)) { watchKeyTyped(session: attachedSession?.session ?? session ?? "") }
                    continue
                }
                typeOrKeep(Data(bytes))
            }
        }

        var first = true
        var announcedHeld = false
        var announcedStopped = false
        var resolvedSession = session
        while true {
            if let e = takeEnd() { return e }
            let client: HostClient
            // 840 (#741): a reconnect starts no daemon for an ended session, nor after `doz daemon stop` (ReconnectRule).
            let rule = ReconnectRule.connect(first: first, sessionEnded: panelShowing())
            do { client = try HostClient.connect(store: store, autostart: rule.autostart, respectStop: rule.respectStop) } catch {
                if first { sayLast(error.localizedDescription); endAttach(.lost(DozableExit.dozableFailed)); return takeEnd() ?? .lost(DozableExit.dozableFailed) }
                if !announcedStopped, !quiet, !panelShowing(), LoginStart.isHeld(store) {
                    say(HostClient.stoppedOnPurpose + " — reattaching then")
                    announcedStopped = true
                }
                sleep(1)
                continue
            }
            announcedStopped = false
            var req = HostRequest(.attach, name: sandbox)
            req.session = resolvedSession
            let watchingNow = isWatching()
            // 617: no session named — its own, opened if needed (823: never for a watcher).
            if resolvedSession == nil, !watchingNow { req.openDefault = true }
            if watchingNow { req.watch = true }
            // 859: the daemon tells this terminal what the agent needs from you (an older daemon never does).
            req.attention = true
            let size = sessionSizeNow()                      // 823: 0×0 watching; one row fewer with the frame
            req.cols = size.cols
            req.rows = size.rows
            req.wake = first ? wake : false
            // 861: the first attach from a terminal that hands off carries its answer (the daemon rewrites the session's file).
            if first, !watchingNow, MacPlace.isPlace(sandbox) { req.terminalHandoff = AttachHandoff.attach }
            // 818: only a terminal stays (never a pipe or a file on stdout); only a session on this Mac.
            if stay, rawMode, isatty(STDOUT_FILENO) != 0, MacPlace.isPlace(sandbox) { req.stay = true }
            let reply: HostMessage?
            do {
                try client.send(req)
                reply = try client.next()
            } catch {
                reply = nil
            }
            guard let reply, reply.ok != nil else {
                if first { sayLast("the daemon closed the connection"); endAttach(.lost(DozableExit.dozableFailed)); return takeEnd() ?? .lost(DozableExit.dozableFailed) }
                usleep(500_000)
                continue
            }
            if reply.ok == false {
                let e = reply.error ?? HostError(.failed, "attach failed")
                sayLast(e.message)
                let code = first ? DozableExit.code(for: e) == DozableExit.failed ? DozableExit.dozableFailed : DozableExit.code(for: e) : DozableExit.failed
                endAttach(.lost(code))
                return takeEnd() ?? .lost(code)
            }
            first = false
            resolvedSession = reply.result?["session"]?.stringValue ?? resolvedSession
            if reply.result?["opened"] == .bool(true), !quiet, let s = resolvedSession {
                say("\(sandbox)'s session \(s) was not running — opened it")
            }
            if let s = resolvedSession { setAttached(s, reply.result?["defaultSession"]?.stringValue) }
            // 823: the frame says the session, where and the mode; a watcher hears it is one (and its session's size).
            outputLock.withLock {
                // 855: another session's reference is never shown or copied for this one.
                if frameSession != (resolvedSession ?? "") { frameRef = nil; frameFolder = nil; frameHolder = nil }
                frameSession = resolvedSession ?? ""; watchedSize = nil; frameOversize = nil; frameFlash = nil
                // 942: the daemon's version — after `doz daemon restart` onto a newer build this attach is older at once.
                frameDaemonVersion = reply.result?["daemonVersion"]?.stringValue
            }
            refreshFrame()
            noticeBehind()
            fetchFrameReference(store: store, sandbox: sandbox)     // 855: its folder, and what Ctrl-] y copies
            if watchingNow, let s = resolvedSession {
                if !quiet { say(TerminalFrame.watchingLine(session: s, key: frameKey)) }
                if !frameShowing() {
                    // Said again over the bottom row once the screen is drawn (the snapshot clears what was said before it).
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
                        outputLock.withLock { lastWatchNotice = Date() }
                        showNotice(BridgeNotice("watching", TerminalFrame.watchingLine(session: s, key: frameKey,
                                                                                               oversize: outputLock.withLock { frameOversize })))
                    }
                }
                checkWatchedSize(store: store, sandbox: sandbox, session: s)
            }
            // 599 (594.B4): the title follows the session (a switch, a hold, a wake).
            let held = reply.result?["state"]?.stringValue == "held"
            setTitle(session: resolvedSession, image: reply.result?["image"]?.stringValue,
                     phase: held ? reply.result?["phase"]?.stringValue ?? "asleep" : "running")
            if held {
                if !announcedHeld && !quiet {
                    let raw = reply.result?["phase"]?.stringValue
                    let phase = raw.map { Out.phaseLabel($0) } ?? "not running"
                    // 617: running but busy (a start finishing, a snapshot being taken): said as such, not "waiting to run".
                    let what = raw == "running" ? "\(sandbox) is busy (an operation is finishing) — waiting for it"
                                                : "\(sandbox) is \(phase) — waiting for it to run"
                    say("\(what) (\(detachKey.map(describeKey) ?? "close the terminal") to detach)")
                }
                announcedHeld = true
            } else {
                announcedHeld = false
            }
            outputLock.withLock { panel = nil; panelNote = nil }
            setSocket(client.fd)
            if !watchingNow { UnixSocket.writeAll(client.fd, Data(ClientWire.resize(sessionSizeNow()))) }
            // 609: the host → client stream as every viewer reads it (`ClientWire.ViewerStream`, shared with
            // each web pane): notices out, the end found, a notice's start held for the next read.
            var stream = ClientWire.ViewerStream()
            var chunk = [UInt8](client.reader.takeRemainder())
            var buf = [UInt8](repeating: 0, count: 65536)
            var ending: ClientWire.Ending?
            var cleared = false                          // 617: both screens cleared before this connection's snapshot
            while true {
                // 599: a bridge's notice (removed from the bytes; drawn once they are written).
                let step = stream.feed(chunk)
                if !cleared, !step.screen.isEmpty { clearBothScreens(); cleared = true }
                // 818: the next program's snapshot — the panel goes (both screens cleared under it).
                if !step.screen.isEmpty, panelShowing() { dropPanel() }
                if let e = step.ending {
                    // 824: the menu restarted this sandbox's session — its new program is attached next.
                    if case .exited = e, endedByMenuRestart() {
                        socketLock.withLock { switchTarget = resolvedSession }
                        break
                    }
                    eraseMenuForEnd()
                    writeOut(step.screen[...])
                    // The session is over: the terminal is put back before the host's last word.
                    restoreTerminal()
                    for n in step.notices where n.kind != NotRunning.kind && n.kind != AttentionNotice.kind { say(n.text) }
                    if !quiet && !step.endingText.isEmpty { say(step.endingText) }
                    ending = e
                    break
                }
                writeOut(step.screen[...])
                for n in step.notices {
                    if n.kind == AttentionNotice.kind { if let a = ClientWire.attention(n) { attentionChanged(a) }; continue }
                    if n.kind == NotRunning.kind { if let p = ClientWire.notRunning(n) { showPanel(p) } } else { showNotice(n) }
                }
                let n = read(client.fd, &buf, buf.count)
                if n < 0 && errno == EINTR { chunk = []; continue }
                if n <= 0 { break }
                chunk = Array(buf[0..<n])
            }
            setSocket(-1)
            if let e = takeEnd() { return e }
            // 599 (594.B4): the menu switched sessions — attach there (the same client, the same terminal).
            if ending == nil, let target = takeSwitch() {
                if target != resolvedSession { resetAttention() }
                resolvedSession = target
                announcedHeld = false
                continue
            }
            if let ending {
                let e: AttachEnd
                switch ending {
                case .exited(let c): e = .ended(c)
                case .noSession: e = .lost(DozableExit.notFound)
                case .stopped: e = .lost(DozableExit.failed)
                }
                endAttach(e)
                return takeEnd() ?? e
            }
            writeOut(stream.flush()[...])
            if !quiet && !announcedHeld { say("connection closed (\(sandbox) is asleep or stopping) — reattaching when it runs…") }
            announcedHeld = true
            usleep(300_000)
        }
    }

    nonisolated(unsafe) private static var retained: [DispatchSourceSignal] = []
    nonisolated(unsafe) private static var retainedTimer: DispatchSourceTimer?
    nonisolated(unsafe) private static var retainedPanelTick: DispatchSourceTimer?

    private static func writeOut(_ bytes: ArraySlice<UInt8>) { writeSession(bytes) }

    /// How many trailing bytes might be the start of either host notice (hold them for the next read).
    /// 609: the one rule every viewer uses (`ClientWire.holdBack`).
    static func holdBack(_ bytes: [UInt8]) -> Int { ClientWire.holdBack(bytes) }
}
