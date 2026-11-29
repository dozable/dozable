import Foundation

/// 790a-fix (F4): the name a person runs this Dozable by, for every hint that prints a command — `doz`, or (a second
/// install beside it, such as doz-dev) the name its wrapper gives in `DOZ_COMMAND_NAME`. Display only: nothing is
/// decided from it. A daemon has it from the command that started it (it inherits that environment).
public enum CommandName {
    /// `DOZ_COMMAND_NAME` when it is a plain command name (letters, digits, `-`, `_`, `.`; at most 32), else `doz`.
    public static func of(_ env: [String: String]) -> String {
        guard let n = env["DOZ_COMMAND_NAME"], !n.isEmpty, n.count <= 32, !n.hasPrefix("-"),
              n.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }) else { return "doz" }
        return n
    }

    /// This process's name for itself: its environment's, else (a daemon) the one its store recorded, else `doz`.
    nonisolated(unsafe) public static var current: String = of(ProcessInfo.processInfo.environment)

    /// The store's record of the name its commands are run by (`<store>/command-name`, one line): written by a command
    /// that was given `DOZ_COMMAND_NAME`, read by a daemon of that store however it was started (a login item, a menu bar
    /// app's doz) — so its hints name what the person types.
    static func file(_ store: DozableStore) -> URL { store.root.appendingPathComponent("command-name") }

    /// A command with `DOZ_COMMAND_NAME` records it for its store (only when it differs; best effort).
    public static func record(_ store: DozableStore, environment env: [String: String] = ProcessInfo.processInfo.environment) {
        guard env["DOZ_COMMAND_NAME"] != nil else { return }
        let n = of(env)
        guard read(store) != n else { return }
        try? store.ensureDirectory()
        try? Data((n + "\n").utf8).write(to: file(store), options: .atomic)
    }

    /// The name a store recorded (nil: none).
    public static func read(_ store: DozableStore) -> String? {
        guard let t = try? String(contentsOf: file(store), encoding: .utf8) else { return nil }
        let n = of(["DOZ_COMMAND_NAME": t.trimmingCharacters(in: .whitespacesAndNewlines)])
        return n == "doz" ? nil : n
    }

    /// A daemon's start: its environment's name, else its store's.
    public static func adopt(_ store: DozableStore, environment env: [String: String] = ProcessInfo.processInfo.environment) {
        if env["DOZ_COMMAND_NAME"] != nil { record(store, environment: env); return }
        if let n = read(store) { current = n }
    }
}
