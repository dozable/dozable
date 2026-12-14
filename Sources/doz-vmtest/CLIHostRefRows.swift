import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host` (alone: `make test-cli-ref`) — a session's reference: `doz sessions ref`, Ctrl-] y and a click on
// the frame's session name (855). The clipboard is the test's own file (`DOZ_TEST_PASTEBOARD`), never the real one;
// harmless programs only (sh). The frame is drawn with colour off (`NO_COLOR`): the plain theme, one row — its words at
// known columns.
//
//  CR1. ref for each --as (agent, commands, attach, name, folder) and --json, with no daemon running — none is started;
//       a missing session exits 2; an ended session can be referred to
//  CR2. --copy fills the clipboard in this Mac's terminal; over ssh it is OSC 52 to the terminal, this Mac's untouched;
//       with no terminal it is refused (nonzero) and the text still printed
//  CR3. in an attach, Ctrl-] y 1 copies the agent paragraph, and the frame says "copied — for an agent"
//  CR4. with the program's mouse on, a click on the session's name in the frame opens the copy choices; an Option (meta)
//       click copies the agent paragraph at once
//  CR5. the frame shows the session's folder, and its live folder after the program cd's (sessions --json: cwd)
//  CR7. (882) attached with the frame for 30 s, the client asks the daemon for no session row (`requests.sessions` still —
//       it was one every 5 s): the folder is read from the process
//  CR6. a fenced session with -e SECRET=… and a launch secret: no value — nor its argv — in any kind, --json or the clipboard
func cliHostRefRows(_ t: CLIHarness, root: URL, work: URL, started: (String) -> Void) {
    print("cli: a session's reference — doz sessions ref, Ctrl-] y, a click on the frame's name")
    let fm = FileManager.default
    let board = root.appendingPathComponent("ref-board.txt")
    let priorBoard = t.env["DOZ_TEST_PASTEBOARD"], priorNoColor = t.env["NO_COLOR"]
    t.env["DOZ_TEST_PASTEBOARD"] = board.path
    defer { t.env["DOZ_TEST_PASTEBOARD"] = priorBoard; t.env["NO_COLOR"] = priorNoColor }
    func clipboard() -> String { (try? String(contentsOf: board, encoding: .utf8)) ?? "" }
    func folder(_ s: String) -> URL {
        let d = work.appendingPathComponent(s)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return URL(fileURLWithPath: realPath(d.path))
    }
    func run(_ s: String, _ script: String, extra: [String] = []) -> CLIRun {
        let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s, "--folder", folder(s).path] + extra + ["--", "/bin/sh", "-c", script],
                      timeout: 60)
        if r.code == 0 { started(s) }
        return r
    }
    func rows() -> [SessionRow] { t.json(["sessions", "@mac"], [SessionRow].self) ?? [] }
    func row(_ s: String) -> SessionRow? { rows().first { $0.name == s } }

    // CR1
    var r = run("cr", "echo CR-READY; sleep 600")
    check(r.code == 0, "CR1 a session cr (\(r.code) \(r.err.prefix(160)))")
    let crFolder = row("cr")?.folder ?? folder("cr").path      // as its record keeps it
    t.run(["daemon", "stop"], timeout: 60)
    check(t.waitFor(20) { !t.hostRunning }, "CR1 …the daemon stopped (the session goes on)")
    let want: [(String, (String) -> Bool)] = [
        ("agent", { $0.hasPrefix("A doz session `cr` (sh) runs on this Mac, with no fence, in \(crFolder).")
                    && $0.contains("`doz sessions screen @mac cr`") && $0.contains("`doz sessions send @mac cr --text \"…\" --enter`")
                    && $0.contains("`doz sessions wait @mac cr --until idle`") && $0.contains("`doz attach @mac cr --watch`") }),
        ("commands", { $0 == "doz sessions screen @mac cr\ndoz sessions send @mac cr --text \"…\" --enter\ndoz sessions wait @mac cr --until idle\ndoz attach @mac cr --watch\n" }),
        ("attach", { $0 == "doz attach @mac cr --watch\n" }),
        ("name", { $0 == "@mac/cr\n" }),
        ("folder", { $0 == crFolder + "\n" }),
    ]
    for (kind, ok) in want {
        r = t.run(["sessions", "ref", "@mac", "cr", "--as", kind], timeout: 30)
        check(r.code == 0 && ok(r.out), "CR1 ref --as \(kind) (\(r.code) \(r.out.prefix(240)) \(r.err.prefix(120)))")
    }
    r = t.run(["sessions", "ref", "@mac", "cr"], timeout: 30)
    check(r.code == 0 && r.out.hasPrefix("A doz session `cr`"), "CR1 …agent is the default")
    r = t.run(["sessions", "ref", "@mac", "cr", "--json"], timeout: 30)
    let refs = (try? JSONSerialization.jsonObject(with: r.outData) as? [String: Any])?["references"] as? [String: String] ?? [:]
    check(r.code == 0 && Set(refs.keys) == ["agent", "commands", "attach", "name", "folder"] && refs["name"] == "@mac/cr",
          "CR1 --json: every kind (\(refs.keys.sorted()))")
    check(!t.hostRunning, "CR1 …and no daemon was started by any of them")
    r = t.run(["sessions", "ref", "@mac", "no-such"], timeout: 30)
    check(r.code == 2 && r.err.contains("no-such"), "CR1 a missing session exits 2 (\(r.code) \(r.err.prefix(160)))")
    r = t.run(["sessions", "ref", "@mac", "cr", "--as", "bogus"], timeout: 30)
    check(r.code != 0 && r.err.contains("agent, commands, attach, name, folder"), "CR1 an unknown --as is refused, naming the kinds")
    r = run("cre", "exit 0")
    check(r.code == 0 && t.waitFor(10) { row("cre")?.ended == true }, "CR1 a session that ended (cre)")
    r = t.run(["sessions", "ref", "@mac", "cre", "--as", "name"], timeout: 30)
    check(r.code == 0 && r.out == "@mac/cre\n", "CR1 …an ended session can be referred to (\(r.code) \(r.err.prefix(120)))")

    // CR2
    try? fm.removeItem(at: board)
    do {
        let c = try PTYClient(t, ["sessions", "ref", "@mac", "cr", "--as", "attach", "--copy"])
        let code = c.exited(within: 30)
        check(code == 0 && clipboard() == "doz attach @mac cr --watch", "CR2 --copy in this Mac's terminal: the clipboard holds it (\(code.map(String.init) ?? "-") \(clipboard().prefix(80)))")
        check(c.text.contains("doz attach @mac cr --watch") && c.text.contains("copied to this Mac's clipboard"), "CR2 …printed too, and said")
        c.close()
    } catch { check(false, "CR2 pty: \(error)") }
    try? fm.removeItem(at: board)
    t.env["SSH_CONNECTION"] = "192.0.2.7 50000 192.0.2.1 22"
    do {
        let c = try PTYClient(t, ["sessions", "ref", "@mac", "cr", "--as", "name", "--copy"])
        let code = c.exited(within: 30)
        let osc = "\u{1B}]52;c;" + Data("@mac/cr".utf8).base64EncodedString() + "\u{07}"
        check(code == 0 && c.text.contains(osc) && c.text.contains("sent to your terminal's clipboard (if it allows it)"),
              "CR2 over ssh: OSC 52 to the terminal, said as such (\(code.map(String.init) ?? "-"))")
        check(!fm.fileExists(atPath: board.path), "CR2 …this Mac's clipboard untouched")
        c.close()
    } catch { check(false, "CR2 ssh pty: \(error)") }
    t.env["SSH_CONNECTION"] = nil
    r = t.run(["sessions", "ref", "@mac", "cr", "--as", "name", "--copy"], timeout: 30)
    check(r.code != 0 && r.out == "@mac/cr\n" && r.err.contains("not copied") && !fm.fileExists(atPath: board.path),
          "CR2 no terminal: refused, the text printed (\(r.code) \(r.err.prefix(160)))")

    // CR3–CR5: attached with the frame, colour off (the plain row: " Dozable  NAME · @mac · FOLDER  ● control …").
    t.env["NO_COLOR"] = "1"
    // CR3
    try? fm.removeItem(at: board)
    do {
        let c = try PTYClient(t, ["attach", "@mac", "cr", "--frame"])
        check(c.wait(20) { $0.text.contains("CR-READY") && $0.text.contains("Dozable  cr · @mac") }, "CR3 attached, framed: \(c.text.suffix(200))")
        Thread.sleep(forTimeInterval: 1.5)                        // the session's reference is read off the keyboard's path
        c.type(byte: 0x1D)
        check(c.wait(10) { $0.text.contains("y copy") || $0.text.contains("copy ") }, "CR3 Ctrl-] opens the menu, with y copy")
        c.type("y")
        check(c.wait(10) { $0.text.contains("Copy a reference to cr") && $0.text.contains("for an agent") }, "CR3 y lists the copy choices")
        c.type("1")
        check(t.waitFor(10) { clipboard().hasPrefix("A doz session `cr` (sh) runs on this Mac") }, "CR3 1 copies the agent paragraph (\(clipboard().prefix(80)))")
        check(c.wait(10) { $0.text.contains("copied — for an agent") }, "CR3 …and the frame says so")
        c.type(byte: 0x1D); c.type(byte: 0x1D)
        _ = c.exited(within: 10)
        c.close()
    } catch { check(false, "CR3 pty: \(error)") }

    // CR4
    r = run("crm", "while :; do printf '\\033[?1000h\\033[?1006h'; echo MOUSE-ON; sleep 1; done")
    check(r.code == 0, "CR4 a session whose program turns mouse reporting on (crm)")
    try? fm.removeItem(at: board)
    do {
        let c = try PTYClient(t, ["attach", "@mac", "crm", "--frame"])
        check(c.wait(20) { $0.text.contains("MOUSE-ON") && $0.text.contains("Dozable  crm · @mac") }, "CR4 attached, framed")
        Thread.sleep(forTimeInterval: 2)
        // The name starts at column 11 of the frame's row (the terminal's last, 30): " Dozable  crm".
        let before = c.text.count
        c.type("\u{1B}[<0;12;30M\u{1B}[<0;12;30m")
        check(c.wait(10) { String($0.text.dropFirst(before)).contains("Copy a reference to crm") }, "CR4 a click on the name opens the copy choices")
        check(!fm.fileExists(atPath: board.path), "CR4 …a plain click copies nothing by itself")
        c.type(byte: 0x1B); Thread.sleep(forTimeInterval: 0.3); c.type(byte: 0x1B)
        Thread.sleep(forTimeInterval: 1.5)
        c.type("\u{1B}[<8;12;30M\u{1B}[<8;12;30m")
        check(t.waitFor(10) { clipboard().hasPrefix("A doz session `crm` (sh)") }, "CR4 an Option (meta) click copies the agent paragraph at once (\(clipboard().prefix(60)))")
        check(c.wait(10) { $0.text.contains("copied — for an agent") }, "CR4 …and the frame says so")
        try? fm.removeItem(at: board)
        let mark = c.text.count
        c.type("\u{1B}[<0;40;20M\u{1B}[<0;40;20m")                // a click on the program's rows: the program's
        Thread.sleep(forTimeInterval: 1)
        check(!String(c.text.dropFirst(mark)).contains("Copy a reference") && !fm.fileExists(atPath: board.path), "CR4 a click elsewhere is the program's")
        c.type(byte: 0x1D); c.type(byte: 0x1D)
        _ = c.exited(within: 10)
        c.close()
    } catch { check(false, "CR4 pty: \(error)") }

    // CR5
    let crf = folder("crf")
    try? fm.createDirectory(at: crf.appendingPathComponent("sub"), withIntermediateDirectories: true)
    r = run("crf", "echo CRF-READY; while [ ! -e go ]; do sleep 0.2; done; cd sub; echo CRF-MOVED; sleep 600")
    check(r.code == 0, "CR5 a session crf")
    do {
        let c = try PTYClient(t, ["attach", "@mac", "crf", "--frame"])
        check(c.wait(20) { $0.text.contains("CRF-READY") && $0.text.contains("crf · @mac · ") && $0.text.contains("crf  ● control") },
              "CR5 the frame shows the folder after the place: \(c.text.suffix(160))")
        check(row("crf")?.cwd == nil, "CR5 …sessions --json: no cwd while it is where it started")
        fm.createFile(atPath: crf.appendingPathComponent("go").path, contents: nil)
        check(t.waitFor(10) { row("crf")?.cwd.map { realPath($0) } == realPath(crf.appendingPathComponent("sub").path) },
              "CR5 after its cd: sessions --json cwd is the live folder (\(row("crf")?.cwd ?? "-"))")
        check(c.wait(15) { $0.text.contains("crf/sub  ● control") }, "CR5 …and the frame shows it: \(c.text.suffix(160))")
        r = t.run(["sessions", "ref", "@mac", "crf", "--as", "folder"], timeout: 30)
        check(r.code == 0 && realPath(r.out.trimmingCharacters(in: .whitespacesAndNewlines)) == realPath(crf.appendingPathComponent("sub").path),
              "CR5 …ref --as folder: the live folder (\(r.out.prefix(120)))")
        c.type(byte: 0x1D); c.type(byte: 0x1D)
        _ = c.exited(within: 10)
        c.close()
    } catch { check(false, "CR5 pty: \(error)") }

    // CR7
    do {
        let c = try PTYClient(t, ["attach", "@mac", "crf", "--frame"])
        check(c.wait(20) { $0.text.contains("crf · @mac") }, "CR7 attached to crf, framed")
        Thread.sleep(forTimeInterval: 3)                          // the attach's one read of the row
        let before = t.json(["daemon", "status"], HostStatus.self)?.requests?["sessions"]
        Thread.sleep(forTimeInterval: 30)
        let after = t.json(["daemon", "status"], HostStatus.self)?.requests?["sessions"]
        check(before != nil && before == after, "CR7 30 s attached: requests.sessions unchanged (\(before.map(String.init) ?? "-") → \(after.map(String.init) ?? "-"))")
        c.type(byte: 0x1D); c.type(byte: 0x1D)
        _ = c.exited(within: 10)
        c.close()
    } catch { check(false, "CR7 pty: \(error)") }
    t.env["NO_COLOR"] = priorNoColor

    // CR6 (a fenced session in a test needs a scratch home; the daemon reads it at its start)
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    let fenceHome = URL(fileURLWithPath: root.path + "-ref-home").resolvingSymlinksInPath()
    let outside = URL(fileURLWithPath: root.path + "-ref").resolvingSymlinksInPath()
    let src = URL(fileURLWithPath: root.path + "-ref-src").resolvingSymlinksInPath()
    for d in [fenceHome, outside, src] { try? fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    let secretValue = "CR6-SECRET-VALUE-855", envValue = "CR6-ENV-VALUE-855", argMark = "CR6-ARGV-MARK-855"
    fm.createFile(atPath: src.appendingPathComponent("token").path, contents: Data((secretValue + "\n").utf8), attributes: [.posixPermissions: 0o600])
    let priorFenceHome = t.env["DOZ_TEST_FENCE_HOME"]
    t.env["DOZ_TEST_FENCE_HOME"] = fenceHome.path
    defer {
        t.run(["sessions", "end", "@mac", "crs", "--yes"], timeout: 30)
        t.env["DOZ_TEST_FENCE_HOME"] = priorFenceHome
        for d in [fenceHome, outside, src] { try? fm.removeItem(at: d) }
    }
    r = t.run(["run", "@mac", "-d", "--fenced", "--session", "crs", "--folder", outside.path, "-e", "CR6_ENV=\(envValue)", "--permissions", "standard,site:api.doz.test:443",
               "--secret", "CR6_TOKEN,src=\(src.path)/token,to=api.doz.test:443", "--", "/bin/sh", "-c", "echo \(argMark); sleep 600"],
              timeout: 90)
    check(r.code == 0 && t.waitFor(10) { row("crs")?.fenced == true }, "CR6 a fenced session with -e and a launch secret (\(r.code) \(r.err.prefix(200)))")
    var seen: [String] = []
    for kind in ["agent", "commands", "attach", "name", "folder"] {
        seen.append(t.run(["sessions", "ref", "@mac", "crs", "--as", kind], timeout: 30).out)
    }
    let json = t.run(["sessions", "ref", "@mac", "crs", "--json"], timeout: 30)
    seen.append(String(decoding: json.outData, as: UTF8.self))
    try? fm.removeItem(at: board)
    do {
        let c = try PTYClient(t, ["sessions", "ref", "@mac", "crs", "--copy"])
        _ = c.exited(within: 30)
        c.close()
    } catch { check(false, "CR6 pty: \(error)") }
    seen.append(clipboard())
    check(seen[0].contains("runs on this Mac, fenced") && clipboard().hasPrefix("A doz session `crs` (sh) runs on this Mac, fenced"),
          "CR6 …its reference says fenced, and was copied (\(clipboard().prefix(80)))")
    let all = seen.joined(separator: "\n")
    for leak in [secretValue, envValue, argMark, "CR6_ENV", "CR6_TOKEN", "api.doz.test", "http://", "https://", "127.0.0.1", "?t="] {
        check(!all.contains(leak), "CR6 no \(leak) in any kind, --json or the clipboard")
    }
}
