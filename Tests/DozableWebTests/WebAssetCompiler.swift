import CryptoKit
import Foundation

/// 838: the web asset compiler (`Scripts/build-web-assets.swift`) as the refusal tests run it — compiled ONCE with
/// `swiftc -O` and run with `--root` on each scratch copy, instead of `swift <script>` JIT-compiling all of it for every
/// case. The binary is kept in the test scratch folder (`DOZ_TEST_WEB_COMPILER_DIR`, which the Makefile's test targets set;
/// else the temporary directory), named by the script's sha256 — an edited script is a new binary, never a stale one.
enum WebAssetCompiler {
    static var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var built: URL?

    /// The compiled compiler: made at the first call of a run, or found from an earlier run of the same script.
    static func binary() throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        if let built { return built }
        let script = root.appendingPathComponent("Scripts/build-web-assets.swift")
        let digest = SHA256.hash(data: try Data(contentsOf: script)).map { String(format: "%02x", $0) }.joined()
        let env = ProcessInfo.processInfo.environment["DOZ_TEST_WEB_COMPILER_DIR"]
        let dir = env.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("doz-webc-compiler")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let binary = dir.appendingPathComponent("build-web-assets-\(digest.prefix(16))")
        if !FileManager.default.isExecutableFile(atPath: binary.path) {
            // Built beside it under a unique name, then renamed: a half-written binary is never run.
            let partial = dir.appendingPathComponent(".build-web-assets-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: partial) }
            let (status, out) = try run(URL(fileURLWithPath: "/usr/bin/env"), ["swiftc", "-O", "-o", partial.path, script.path])
            guard status == 0 else { throw CompileFailed(output: out) }
            guard rename(partial.path, binary.path) == 0 else { throw CompileFailed(output: "rename: \(String(cString: strerror(errno)))") }
        }
        built = binary
        return binary
    }

    /// Runs the compiler on the package at `package` (a scratch copy holding `Sources/DozableWeb/WebSource`): its exit
    /// status and its output (stdout and stderr together).
    static func compile(package: URL, check: Bool = false) throws -> (Int32, String) {
        try run(try binary(), ["--root", package.path] + (check ? ["--check"] : []))
    }

    struct CompileFailed: Error, CustomStringConvertible {
        let output: String
        var description: String { "swiftc -O Scripts/build-web-assets.swift failed:\n\(output)" }
    }

    private static func run(_ executable: URL, _ arguments: [String]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
}
