import Darwin
import Foundation
import DozableHost
import DozableKit

/// 855: how a copy made by doz itself (`doz sessions ref --copy`, the attach client's Ctrl-] y) reaches the person's
/// clipboard. Pure decision (`CopyOutTests`), then the write.
///
/// - This Mac's own terminal: this Mac's pasteboard (`MacPasteboard.write`: pbcopy by argv, or the test's file).
/// - Over ssh, or inside a doz session (`DOZ_TTY` — the session's own pty): OSC 52 (`ESC ] 52 ; c ; BASE64 BEL`) to the
///   terminal. Over ssh pbcopy would fill the REMOTE Mac's clipboard; OSC 52 reaches the person's own terminal. Inside a
///   session the daemon's bridge takes it — with its notice and the session's clipboard setting.
/// - No terminal: refused (the text is printed all the same).
///
/// OSC 52 cannot be confirmed, so it is said as "sent to your terminal's clipboard (if it allows it)".
enum CopyOut {
    enum Route: Equatable {
        case pasteboard
        case osc52
        case refused(String)
    }

    /// The route for a process with this environment. `terminal`: it has a terminal to write to (the controlling tty, or a
    /// standard descriptor that is one). In a guarded test run the pasteboard is only ever the test's file
    /// (`DOZ_TEST_PASTEBOARD`): without it a copy is refused, never the real clipboard.
    static func route(environment env: [String: String], terminal: Bool) -> Route {
        let ssh = !(env["SSH_CONNECTION"] ?? "").isEmpty || !(env["SSH_TTY"] ?? "").isEmpty
        let inSession = !(env["DOZ_TTY"] ?? "").isEmpty
        if ssh || inSession {
            return terminal ? .osc52 : .refused("no terminal to send it to")
        }
        guard terminal else { return .refused("no terminal") }
        if TestSafety.guarded(env), (env["DOZ_TEST_PASTEBOARD"] ?? "").isEmpty {
            return .refused("a test copies only to its own file (DOZ_TEST_PASTEBOARD)")
        }
        return .pasteboard
    }

    /// OSC 52's bytes: the clipboard (`c`), the text in base64, ended by BEL.
    static func osc52(_ text: String) -> [UInt8] {
        Array("\u{1B}]52;c;\(Data(text.utf8).base64EncodedString())\u{07}".utf8)
    }

    /// What was done, in a person's words (stderr, the toast).
    enum Outcome: Equatable {
        case copied, sent, refused(String), failed
        var words: String {
            switch self {
            case .copied: "copied to this Mac's clipboard"
            case .sent: "sent to your terminal's clipboard (if it allows it)"
            case .refused(let why): "not copied: \(why)"
            case .failed: "not copied: the clipboard could not be written"
            }
        }
        var done: Bool { self == .copied || self == .sent }
    }

    /// Copy `text` by `route`; `writeTerminal` writes OSC 52 to the terminal (false: it could not).
    static func copy(_ text: String, route: Route, environment env: [String: String] = ProcessInfo.processInfo.environment,
                     writeTerminal: ([UInt8]) -> Bool) -> Outcome {
        switch route {
        case .refused(let why): return .refused(why)
        case .pasteboard: return MacPasteboard.write(Data(text.utf8), environment: env) ? .copied : .failed
        case .osc52: return writeTerminal(osc52(text)) ? .sent : .failed
        }
    }

    /// The terminal a command (not the attach client) writes OSC 52 to: the controlling terminal, else `$DOZ_TTY` (a
    /// session's pty), else stderr or stdout when it is one. -1: none.
    static func commandTerminal(environment env: [String: String] = ProcessInfo.processInfo.environment) -> (fd: Int32, owned: Bool) {
        let tty = open("/dev/tty", O_WRONLY | O_NOCTTY | O_CLOEXEC)
        if tty >= 0 { return (tty, true) }
        if let p = env["DOZ_TTY"], p.hasPrefix("/dev/") {
            let fd = open(p, O_WRONLY | O_NOCTTY | O_CLOEXEC)
            if fd >= 0, isatty(fd) != 0 { return (fd, true) }
            if fd >= 0 { close(fd) }
        }
        if isatty(STDERR_FILENO) != 0 { return (STDERR_FILENO, false) }
        if isatty(STDOUT_FILENO) != 0 { return (STDOUT_FILENO, false) }
        return (-1, false)
    }
}
