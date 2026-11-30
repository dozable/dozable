import Darwin
import Foundation

// 791n: a FAKE Claude Code for `doz agent new NAME --from claude:ID` — this very binary, run through a link named `claude`
// (main.swift dispatches on the name). A compiled program, because macOS hides a system binary's environment (`/bin/sh`'s)
// from other processes, and the move reads the environment a program was started with, as it does Claude's.
//
// It does what the move relies on in Claude Code 2.1.332 (the P0 probe): it writes `$FAKE_CLAUDE_SESSIONS/<pid>.json` with
// `sessionId`, `cwd`, `name`/`nameSource`, `status` (`busy` while a `busy` file is in its folder, else `idle`), `kind`
// `interactive` and, with `--remote-control`, a `bridgeSessionId` derived from the conversation (so a resume reattaches to the
// same one); a hang-up (or SIGTERM) is a clean exit that removes the record and leaves `ended-<pid>` in its folder. It writes
// what it sees — its argv, environment and folder — to `view-<pid>.json` (AD10's diff). Resumed (`--resume ID`) with
// `--bad`, it refuses as Claude refuses an unknown option and exits 1 (AD8). Only ever started by the suite, in its folder.
func fakeClaudeMoveMain() -> Never {
    let env = ProcessInfo.processInfo.environment
    let a = Array(CommandLine.arguments.dropFirst())
    var resume: String?, sid: String?, name: String?
    var i = 0
    while i < a.count {
        let w = a[i], next = i + 1 < a.count ? a[i + 1] : nil
        if (w == "--resume" || w == "-r"), let n = next { resume = n.lowercased(); i += 2; continue }
        if w == "--session-id", let n = next { sid = n.lowercased(); i += 2; continue }
        if (w == "--name" || w == "-n"), let n = next { name = n; i += 2; continue }
        i += 1
    }
    if resume != nil, a.contains("--bad") { print("error: unknown option '--bad'"); exit(1) }
    guard let sessions = env["FAKE_CLAUDE_SESSIONS"] else { print("fake claude: no FAKE_CLAUDE_SESSIONS"); exit(2) }
    let id = resume ?? sid ?? UUID().uuidString.lowercased()
    let cwd = FileManager.default.currentDirectoryPath
    let pid = getpid()
    let view: [String: Any] = ["argv": CommandLine.arguments, "env": env, "cwd": cwd, "conversation": id]
    try? JSONSerialization.data(withJSONObject: view, options: [.sortedKeys]).write(to: URL(fileURLWithPath: "\(cwd)/view-\(pid).json"))
    if let projects = env["FAKE_CLAUDE_PROJECTS"] {
        let dir = projects + "/" + String(cwd.unicodeScalars.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let t = dir + "/" + id + ".jsonl"
        if !FileManager.default.fileExists(atPath: t) {
            try? Data("{\"type\":\"user\",\"cwd\":\"\(cwd)\",\"message\":{\"content\":\"remember: pineapple\"}}\n".utf8).write(to: URL(fileURLWithPath: t))
        }
    }
    let record = sessions + "/\(pid).json"
    func write() {
        fakeClaudeLock.lock(); defer { fakeClaudeLock.unlock() }
        var r: [String: Any] = ["pid": pid, "sessionId": id, "cwd": cwd, "kind": "interactive",
                                // 792 (AD-F1): a `shell` file — idle at its prompt with a background task (Claude says "shell").
                                "status": FileManager.default.fileExists(atPath: cwd + "/busy") ? "busy"
                                    : FileManager.default.fileExists(atPath: cwd + "/shell") ? "shell" : "idle"]
        if let name { r["name"] = name; r["nameSource"] = "user" }
        if a.contains("--remote-control") { r["bridgeSessionId"] = "session_" + id.prefix(8) }
        let tmp = record + ".tmp"
        try? JSONSerialization.data(withJSONObject: r).write(to: URL(fileURLWithPath: tmp))
        rename(tmp, record)
    }
    try? FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
    for s in [SIGHUP, SIGTERM] {
        signal(s, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: s, queue: .global())
        src.setEventHandler {
            fakeClaudeLock.lock()
            unlink(record)
            FileManager.default.createFile(atPath: "\(cwd)/ended-\(pid)", contents: Data("ended cleanly\n".utf8))
            print("ended cleanly")
            exit(0)
        }
        src.resume()
        fakeClaudeSignalSources.append(src)
    }
    print("fake-claude \(resume.map { "resumed \($0)" } ?? "new \(id)")")
    while true {
        write()
        usleep(300_000)
    }
}

nonisolated(unsafe) var fakeClaudeSignalSources: [DispatchSourceSignal] = []
let fakeClaudeLock = NSLock()
