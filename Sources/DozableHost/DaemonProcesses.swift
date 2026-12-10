import Darwin
import Foundation

/// 840 (#741) — the LAUNCHED daemon processes of this user, read from the process table: `<doz> daemon start --foreground
/// --launched --store <store> …`, the one form `HostLauncher.spawnHostProcess` starts. The store's lock stays the answer to
/// "is a daemon up?" (`DozableStore.hostIsRunning`); this is what `doz daemon stop` and `status` add when the lock says no:
/// a launched daemon of THIS store that does not hold its lock (starting before it takes it, or exiting after it let go — a
/// stop used to say "no daemon is running" and leave it), and a daemon of ANOTHER store (a doz with another `--store`,
/// `DOZ_STORE` or `store.path` stops nothing of it — said, with the command that would). Only this user's processes, only
/// that exact form; a process is never matched by its name.
public struct DaemonProcess: Equatable, Sendable {
    public var pid: pid_t
    /// The `--store` it was started with, as given.
    public var store: String

    public init(pid: pid_t, store: String) { self.pid = pid; self.store = store }
}

public enum DaemonProcesses {
    /// The store a launched daemon's argv names (nil: not a launched daemon). The words come after the program:
    /// `daemon start` (or the 0.40 build's `host start`, which the temporary migration still takes as a daemon), then
    /// `--foreground`, `--launched` and `--store PATH` among its options.
    public static func launchedStore(_ argv: [String]) -> String? {
        guard argv.count >= 3 else { return nil }
        let words = Array(argv.dropFirst())
        guard let i = words.indices.first(where: { i in
            i + 1 < words.count && ["daemon", "host"].contains(words[i]) && words[i + 1] == "start"
        }) else { return nil }
        let options = Array(words[(i + 2)...])
        guard options.contains("--foreground"), options.contains("--launched"),
              let s = options.firstIndex(of: "--store"), s + 1 < options.count, !options[s + 1].isEmpty else { return nil }
        return options[s + 1]
    }

    /// Whether `path` names `store` (both standardized, links resolved).
    public static func same(_ path: String, _ store: DozableStore) -> Bool {
        func canonical(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }
        return canonical(path) == canonical(store.root.path)
    }

    /// Every launched daemon of this user (never this process).
    public static func all() -> [DaemonProcess] { all(pids: MacFenceStop.userPids, arguments: StubAgent.processArguments) }

    /// `all`, its seams given (a test's own process list).
    static func all(pids: () -> [pid_t], arguments: (pid_t) -> [String]?) -> [DaemonProcess] {
        pids().compactMap { pid in
            guard pid != getpid(), let argv = arguments(pid), let s = launchedStore(argv) else { return nil }
            return DaemonProcess(pid: pid, store: s)
        }
    }

    /// `all`, split: this store's, and every other store's.
    public static func split(_ all: [DaemonProcess], store: DozableStore) -> (mine: [DaemonProcess], others: [DaemonProcess]) {
        (all.filter { same($0.store, store) }, all.filter { !same($0.store, store) })
    }

    /// Stop this store's launched daemons that do NOT hold its lock (call only when `hostIsRunning()` is false): SIGTERM
    /// (one still waiting for the lock has loaded nothing, and goes; one past it hibernates as on any stop), then wait up
    /// to `seconds` for each to go. Answers the pids that went.
    public static func stopUnlocked(_ found: [DaemonProcess], seconds: Double = 10) -> [pid_t] {
        for p in found { kill(p.pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(seconds)
        func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
        while found.contains(where: { alive($0.pid) }) && Date() < deadline { usleep(50_000) }
        return found.map(\.pid).filter { !alive($0) }
    }

    /// The line for a daemon of another store (`doz daemon stop --store S` stops it).
    public static func otherStoreLine(_ p: DaemonProcess, command: String = CommandName.current, verb: String) -> String {
        "a daemon of another store runs (pid \(p.pid), store \(DisplayPath.tilde(p.store))) — \(command) daemon \(verb) --store \(DisplayPath.tilde(p.store))"
    }
}
