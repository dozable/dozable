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

    public static let current: String = of(ProcessInfo.processInfo.environment)
}
