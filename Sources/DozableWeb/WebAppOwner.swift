import Foundation
import Darwin

/// 791 (W-F2): the app a dashboard was started for — the menu bar app runs `doz ui … --for-app PID` for every way it
/// starts one (its window, Open in Browser, a workspace's Open). The dashboard watches that process; once it is gone,
/// for any reason (a quit, a kill, a crash), the dashboard asks itself to stop when unused, so it stops once no page of
/// it is open. A dashboard started by hand has none, and is never stopped this way nor adopted. No key: a name, a pid
/// and the executable's path (what tells the app from a later process that got its pid).
public struct WebStartedFor: Codable, Sendable, Equatable {
    /// The app's name ("Dozable", "Dozable Dev"): its bundle's name, else the executable's.
    public var app: String
    public var pid: Int32
    /// The executable's path when the dashboard was told (`proc_pidpath`).
    public var path: String

    public init(app: String, pid: Int32, path: String) {
        self.app = app; self.pid = pid; self.path = path
    }
}

public enum WebAppOwner {
    /// The executable of process `pid` now; nil when no such process runs (or it has exited and not been reaped).
    public static func executablePath(_ pid: Int32) -> String? {
        guard pid > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    /// Who `pid` is, now; nil when no such process runs.
    public static func identify(_ pid: Int32) -> WebStartedFor? {
        executablePath(pid).map { WebStartedFor(app: appName(path: $0), pid: pid, path: $0) }
    }

    /// "…/Dozable Dev.app/Contents/MacOS/Dozable" → "Dozable Dev"; a bare executable → its file name.
    public static func appName(path: String) -> String {
        let parts = path.split(separator: "/")
        if let bundle = parts.last(where: { $0.hasSuffix(".app") }) { return String(bundle.dropLast(4)) }
        return parts.last.map(String.init) ?? path
    }

    /// The process is still the one the dashboard was told about: the same pid, the same executable.
    public static func isRunning(_ s: WebStartedFor) -> Bool { executablePath(s.pid) == s.path }

    /// What the dashboard does about its app, at each look.
    public enum Decision: Equatable, Sendable {
        /// Started by hand: no app to watch — never stopped this way.
        case startedByHand
        /// The app still runs: nothing to do.
        case appRunning
        /// The app is gone: stop once nothing is in use.
        case stopWhenUnused
    }

    public static func decide(_ startedFor: WebStartedFor?, isRunning: (WebStartedFor) -> Bool = WebAppOwner.isRunning) -> Decision {
        guard let startedFor else { return .startedByHand }
        return isRunning(startedFor) ? .appRunning : .stopWhenUnused
    }

    /// A relaunched app's `adopt-app PID`: the watch moves to the new process. Only a dashboard started for an app is
    /// adopted — one started by hand stays the person's.
    public enum Adoption: Equatable, Sendable {
        case adopted(WebStartedFor)
        case refused(String)
    }

    public static func adopt(current: WebStartedFor?, new: WebStartedFor?) -> Adoption {
        guard current != nil else { return .refused("this dashboard was started by hand: it is never adopted") }
        guard let new else { return .refused("no such process") }
        return .adopted(new)
    }

    /// `adopt-app PID` → the pid; nil when the line is not one.
    public static func adoptLine(_ command: String) -> Int32? {
        guard command.hasPrefix("adopt-app "), let pid = Int32(command.dropFirst("adopt-app ".count)), pid > 1 else { return nil }
        return pid
    }
}
