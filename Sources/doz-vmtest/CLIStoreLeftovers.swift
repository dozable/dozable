import Darwin
import DozableHost
import Foundation

// 887: the end-of-run check every `test-cli-*` suite that starts held sessions (deckhold-mac, the stub agent, a fake claude)
// ends with. A holder outlives `doz daemon stop` by design, so a row that starts one and does not end it leaves a process
// running for ever (on 14 Dec 2026 a Mac still ran 20 from 2 Dec). This lists the processes tied to THIS run's scratch store
// — never any other — prints a FAIL row naming each, and ends them: SIGTERM, then SIGKILL after a grace period.
//
// "Tied to the store": the process's argv or environment holds the store's path, or its environment's `DECKHOLD_DIR` is the
// store's socket folder (`MacPlace.socketDirectory`, `$DARWIN_USER_TEMP_DIR/dh-<8 hex of the store path>`) — a holder's
// argv names neither, its environment names the socket folder. `ps -E` shows the environment of this user's processes.

struct StoreLeftover: Equatable {
    let pid: Int32
    let command: String
}

/// The pure part: which lines of `ps -axE -ww -o pid=,command=` belong to the store. A path matches only whole (what follows
/// it ends the path: "/", a space, a quote or a separator), so `/tmp/dzo-1` never claims `/tmp/dzo-1-mhx`; `excluding` never.
func storeLeftovers(psOutput: String, storePath: String, socketDirectory: String, excluding: Set<Int32>) -> [StoreLeftover] {
    func names(_ line: String, _ path: String) -> Bool {
        guard !path.isEmpty, path != "/" else { return false }
        var from = line.startIndex
        while let r = line.range(of: path, range: from..<line.endIndex) {
            let next = r.upperBound == line.endIndex ? nil : line[r.upperBound]
            // The path ends here: the end, its own subfolder ("/"), a space, a quote or a separator — never "-" or ".",
            // so `/tmp/dzo-1` never claims `/tmp/dzo-1-other` or `/tmp/dzo-1.old` (another run's store).
            if next == nil || next == "/" || next!.isWhitespace || "\"':;,=)".contains(next!) { return true }
            from = r.upperBound
        }
        return false
    }
    var found: [StoreLeftover] = []
    for raw in psOutput.split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard let space = line.firstIndex(of: " "), let pid = Int32(line[line.startIndex..<space]), !excluding.contains(pid) else { continue }
        let command = String(line[space...]).trimmingCharacters(in: .whitespaces)
        if names(command, storePath) || names(command, socketDirectory) { found.append(StoreLeftover(pid: pid, command: command)) }
    }
    return found
}

/// What a leftover is called in a row: its program and, for a holder or a stub agent, its session — never its environment.
private func leftoverName(_ l: StoreLeftover) -> String {
    let words = l.command.split(separator: " ", maxSplits: 40, omittingEmptySubsequences: true).prefix(14).map(String.init)
    let argv = words.prefix { !$0.contains("=") || $0.hasPrefix("-") || $0.hasPrefix("/") }
    return "pid \(l.pid) " + argv.joined(separator: " ")
}

private func psOfThisUser() -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-axE", "-ww", "-o", "pid=,command="]
    let o = Pipe()
    p.standardOutput = o
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let d = o.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: d, as: UTF8.self)
}

/// Lists, reports (one FAIL row per leftover, then a PASS when there is none) and ends the store's leftover processes.
/// Call it from a suite's teardown AFTER its sessions are ended and its daemon stopped, BEFORE the scratch store is removed.
/// Returns what it found.
@discardableResult
func cliEndStoreLeftovers(_ suite: String, store: DozableStore, extraPaths: [String] = [], grace: TimeInterval = 3) -> [StoreLeftover] {
    let me = getpid()
    let mine: Set<Int32> = [me, getppid()]
    let paths = [store.root.standardizedFileURL.path, store.root.path] + extraPaths
    let sockets = MacPlace.socketDirectory(store: store)
    func scan() -> [StoreLeftover] {
        var all: [StoreLeftover] = []
        for p in Set(paths) {
            for l in storeLeftovers(psOutput: psOfThisUser(), storePath: p, socketDirectory: sockets, excluding: mine) where !all.contains(l) { all.append(l) }
        }
        return all
    }
    let left = scan()
    if left.isEmpty {
        check(true, "\(suite): no process of this run's store left behind (checked its path and its socket folder)")
        return []
    }
    for l in left { check(false, "\(suite): left behind by a row that did not end it — \(leftoverName(l))") }
    for l in left { kill(l.pid, SIGTERM) }
    let deadline = Date().addingTimeInterval(grace)
    while Date() < deadline, !scan().isEmpty { usleep(200_000) }
    for l in scan() { kill(l.pid, SIGKILL) }
    return left
}

// The run's watchdog (`perl -e 'alarm N; exec …'` in the Makefile) kills a suite that overruns with SIGALRM, and a person's
// Ctrl-C is SIGINT: neither runs a `defer`, so every holder the suite had started outlived it (887: the `at`, `rd` and `tui`
// sessions of 30 Nov). A suite that starts held sessions registers its store here; on one of those signals the process ends
// what each registered store's run left, prints a FAIL row for it, and exits 124 (the watchdog) / 130.
nonisolated(unsafe) private var trackedStores: [(suite: String, store: DozableStore)] = []
nonisolated(unsafe) private var signalSources: [DispatchSourceSignal] = []

/// Call at the start of a suite that starts held sessions, once its scratch store is known.
func cliTrackStoreForLeftovers(_ suite: String, store: DozableStore) {
    trackedStores.append((suite, store))
    guard signalSources.isEmpty else { return }
    for (sig, code) in [(SIGALRM, Int32(124)), (SIGINT, 130), (SIGTERM, 143)] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue(label: "doz.vmtest.leftovers.\(sig)"))
        src.setEventHandler {
            check(false, "the run was cut short (signal \(sig)): ending what it left running")
            for t in trackedStores { cliEndStoreLeftovers(t.suite, store: t.store, grace: 1) }
            fflush(stdout)
            _exit(code)
        }
        src.resume()
        signalSources.append(src)
    }
}
