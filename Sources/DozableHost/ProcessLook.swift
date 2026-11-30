import Darwin
import Foundation

/// 791n — what a process of this user's is, read from the outside and READ-ONLY: its whole argv and the environment it was
/// STARTED with (both from `KERN_PROCARGS2`, no cap on the count), its folder (`PROC_PIDVNODEPATHINFO`), its terminal
/// (`kinfo_proc`'s `e_tdev`, through `devname`), its parent, its start time and its executable (`proc_pidpath`). Only this
/// user's processes are read (`kp_eproc.e_ucred.cr_uid`); another user's answer nil. Nothing here signals anything.
/// `ProcessLookTests` reads the test's own child process (over 16 arguments, its environment, its folder, its terminal).
public struct ProcessFacts: Codable, Equatable, Sendable {
    public var pid: Int
    public var argv: [String]
    /// The environment it was started with (`NAME=VALUE` pairs after argv in `KERN_PROCARGS2`) — what Claude later changes in
    /// its own environment is its own. Never stored: the plan keeps NAMES only.
    public var environment: [String: String]
    public var cwd: String?
    /// `/dev/ttys003` (nil: no terminal).
    public var tty: String?
    public var ppid: Int?
    public var startedAt: Date?
    public var executable: String?

    public init(pid: Int, argv: [String], environment: [String: String], cwd: String? = nil, tty: String? = nil, ppid: Int? = nil,
                startedAt: Date? = nil, executable: String? = nil) {
        self.pid = pid; self.argv = argv; self.environment = environment; self.cwd = cwd; self.tty = tty; self.ppid = ppid
        self.startedAt = startedAt; self.executable = executable
    }

    /// `ttys003` (nil: no terminal).
    public var ttyName: String? { tty.map { ($0 as NSString).lastPathComponent } }
}

public enum ProcessLook {
    /// Every fact about `pid`, or nil (gone, not this user's, unreadable).
    public static func facts(_ pid: Int) -> ProcessFacts? {
        guard pid > 1, let k = kinfo(pid), k.kp_eproc.e_ucred.cr_uid == getuid() else { return nil }
        guard let a = argvAndEnvironment(pid) else { return nil }
        let tv = k.kp_proc.p_un.__p_starttime
        let started = Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
        var tty: String?
        let dev = k.kp_eproc.e_tdev
        if dev != -1, dev != 0, let n = devname(dev, S_IFCHR) { tty = "/dev/" + String(cString: n) }
        return ProcessFacts(pid: pid, argv: a.argv, environment: a.environment, cwd: cwd(pid), tty: tty,
                            ppid: Int(k.kp_eproc.e_ppid), startedAt: started, executable: executable(pid))
    }

    /// Whether `pid` is alive (ours or not — `EPERM` is alive).
    public static func alive(_ pid: Int) -> Bool { pid > 1 && (kill(pid_t(pid), 0) == 0 || errno == EPERM) }

    static func kinfo(_ pid: Int) -> kinfo_proc? {
        var k = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&mib, 4, &k, &size, nil, 0) == 0, size > 0 else { return nil }
        return k
    }

    /// The executable's path (`proc_pidpath`), or nil.
    public static func executable(_ pid: Int) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid_t(pid), &buf, UInt32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    /// The process's current folder, or nil.
    public static func cwd(_ pid: Int) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid_t(pid), PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[0..<end], as: UTF8.self)
        }
        return path.hasPrefix("/") ? path : nil
    }

    /// `KERN_PROCARGS2` read whole: argc, the executable's path, padding, argv, then the environment's strings.
    static func argvAndEnvironment(_ pid: Int) -> (argv: [String], environment: [String: String])? {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: Int(argmax))
        mib = [CTL_KERN, KERN_PROCARGS2, Int32(pid)]
        size = buf.count
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        return parse(Array(buf.prefix(size)))
    }

    /// The parse of a `KERN_PROCARGS2` buffer (pure — `ProcessLookTests`).
    static func parse(_ buf: [UInt8]) -> (argv: [String], environment: [String: String])? {
        guard buf.count > 4 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        guard argc >= 0, argc < 1 << 20 else { return nil }
        var i = 4
        while i < buf.count, buf[i] != 0 { i += 1 }          // the executable's path
        while i < buf.count, buf[i] == 0 { i += 1 }          // its padding
        var argv: [String] = []
        while argv.count < argc, i < buf.count {
            let start = i
            while i < buf.count, buf[i] != 0 { i += 1 }
            argv.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        var env: [String: String] = [:]
        while i < buf.count {
            let start = i
            while i < buf.count, buf[i] != 0 { i += 1 }
            if i == start { break }                          // an empty string ends the environment
            let s = String(decoding: buf[start..<i], as: UTF8.self)
            if let eq = s.firstIndex(of: "="), eq != s.startIndex {
                let k = String(s[..<eq])
                if env[k] == nil { env[k] = String(s[s.index(after: eq)...]) }
            }
            i += 1
        }
        return (argv, env)
    }
}
