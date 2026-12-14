import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host` (alone: `make test-cli-watch`, `CLI_HOST_ONLY=watch`) — `doz sessions watch @mac --json`, the
// status of this Mac's sessions as it changes, end to end: the real signed doz, its daemon and deckhold-mac, the FAKE
// agent of the attention rows (it reports what the suite writes into its step files). Never a real agent.
//
//  SW1. hello, then snapshot, then a status line for working → idle, in that order, within a second or two of the
//       report; never the program's message or title; while it streams, `requests.sessions` does not move (and it
//       counts each `doz sessions @mac`)
//  SW2. a session's end is one `ended` line
//  SW3. no daemon: exit 6 at once, and no daemon is started
//  SW4. `doz daemon stop` under a watcher: it exits 6, and no daemon is started again
//  SW5. the watcher's stdin closed: it exits 0
//  SW6. `doz events --json` is unchanged: the status change is there, no `ended` field anywhere
func cliHostWatchRows(_ t: CLIHarness, root: URL, started: (String) -> Void) {
    print("cli: doz sessions watch @mac — the status stream (a fake agent)")
    let fm = FileManager.default
    let agent = root.appendingPathComponent("watch-agent.sh")
    try? attentionFakeAgent.write(to: agent, atomically: true, encoding: .utf8)
    func folder(_ s: String) -> URL {
        let d = root.appendingPathComponent("sw-" + s).resolvingSymlinksInPath()
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return URL(fileURLWithPath: realPath(d.path))
    }
    var steps: [String: Int] = [:]
    func report(_ s: String, _ body: String) {
        let n = (steps[s] ?? 0) + 1
        steps[s] = n
        try? body.write(to: folder(s).appendingPathComponent("step\(n)"), atomically: true, encoding: .utf8)
    }
    func start(_ s: String, first: String) -> Bool {
        report(s, first)
        let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s, "--folder", folder(s).path, "--", "/bin/sh", agent.path], timeout: 60)
        if r.code == 0 { started(s) }
        return r.code == 0
    }
    func lines(_ c: AttachedClient) -> [[String: Any]] {
        c.text.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    }
    // Each line as "type[:state]" — what a check names when it fails.
    func summary(_ ls: [[String: Any]]) -> String {
        ls.map { l in
            let t = l["type"] as? String ?? "?"
            let who = (l["session"] as? String).map { "(\($0))" } ?? ""
            guard t == "status" else { return t + who }
            return "status:" + (((l["status"] as? [String: Any])?["state"] as? String) ?? "null") + "@" + (((l["status"] as? [String: Any])?["updatedAt"] as? String)?.suffix(13).description ?? "") + who
        }.joined(separator: " ")
    }
    func requests() -> [String: Int] { t.json(["daemon", "status"], HostStatus.self)?.requests ?? [:] }
    let secret = "SW-SECRET-WORDS"
    let b64 = Data(secret.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")

    // SW1
    check(start("sw", first: "state=working:app=fake-agent:msg=\(b64)"), "SW1 a fake agent sw, working")
    check(t.waitFor(10) { t.sessions(MacPlace.name).first { $0.name == "sw" }?.status?.state == .working }, "SW1 …it reports working")
    let before = requests()["sessions"] ?? 0
    for _ in 0..<3 { _ = t.run(["sessions", "@mac", "--json"], timeout: 30) }
    let afterLs = requests()["sessions"] ?? 0
    check(afterLs - before == 3, "SW1 requests.sessions counts each doz sessions @mac (\(before) → \(afterLs))")
    guard let w = try? AttachedClient(t, ["sessions", "watch", "@mac", "--json"]) else { check(false, "SW1 watch started"); return }
    check(w.wait(10) { lines($0).count >= 2 }, "SW1 hello and snapshot arrive: \(w.text.prefix(400)) \(w.err.text.prefix(200))")
    var got = lines(w)
    check(got.first?["type"] as? String == "hello" && got.first?["stream"] as? String == "sessions-watch" && got.first?["v"] as? Int == 1
          && got.first?["place"] as? String == "@mac" && (got.first?["daemon"] as? String)?.isEmpty == false,
          "SW1 the first line is hello (\(got.first ?? [:]))")
    let snap = got.count > 1 ? got[1] : [:]
    let snapRow = (snap["sessions"] as? [[String: Any]])?.first { $0["name"] as? String == "sw" }
    check(snap["type"] as? String == "snapshot" && (snapRow?["status"] as? [String: Any])?["state"] as? String == "working"
          && snapRow?["ended"] as? Bool == false, "SW1 the second is the snapshot, sw working (\(snapRow ?? [:]))")
    let streamingBefore = requests()["sessions"] ?? 0
    let t0 = Date()
    report("sw", "state=idle:app=fake-agent")
    let idleSeen = w.wait(5) { lines($0).contains { $0["type"] as? String == "status" && ($0["status"] as? [String: Any])?["state"] as? String == "idle" } }
    let latency = Date().timeIntervalSince(t0)
    check(idleSeen && latency < 2, "SW1 a status line for idle, \(String(format: "%.2f", latency)) s after the report")
    got = lines(w)
    let types = got.filter { $0["session"] == nil || $0["session"] as? String == "sw" }.compactMap { $0["type"] as? String }   // sw's (the suite's other sessions may end meanwhile)
    check(types.prefix(2) == ["hello", "snapshot"] && types.dropFirst(2).allSatisfy { $0 == "status" }, "SW1 in order: \(types)")
    let idle = got.first { ($0["status"] as? [String: Any])?["state"] as? String == "idle" }?["status"] as? [String: Any]
    check(idle?["app"] as? String == "fake-agent" && idle?["updatedAt"] is String && idle?.keys.contains("kind") == true,
          "SW1 …its status: state, kind, app, updatedAt (\(idle ?? [:]))")
    check(!w.text.contains(secret) && !w.text.contains("message") && !w.text.contains("title"), "SW1 never the program's message or title")
    Thread.sleep(forTimeInterval: 6)                                            // a polling reader would have asked by now
    let streamingAfter = requests()["sessions"] ?? 0
    check(streamingAfter == streamingBefore, "SW1 while it streams, requests.sessions does not move (\(streamingBefore) → \(streamingAfter))")
    check(requests()["session-watch"] == 1, "SW1 …one session-watch request (\(requests()))")

    // SW6 (beside the watcher): doz events --json
    if let ev = try? AttachedClient(t, ["events", "--json"]) {
        Thread.sleep(forTimeInterval: 1)
        report("sw", "state=working:app=fake-agent")
        check(ev.wait(8) { $0.text.contains("session-status") && $0.text.contains("working") }, "SW6 doz events --json has the status change")
        check(w.wait(8) { lines($0).filter { ($0["status"] as? [String: Any])?["state"] as? String == "working" }.count >= 1 },
              "SW6 …and so does the watcher")

        // SW2: the end
        let r = t.run(["sessions", "end", "@mac", "sw", "--yes"], timeout: 30)
        check(r.code == 0, "SW2 sw ended (\(r.code))")
        check(w.wait(10) { lines($0).contains { $0["type"] as? String == "ended" && $0["session"] as? String == "sw" } },
              "SW2 one ended line: \(summary(lines(w)))")
        Thread.sleep(forTimeInterval: 1)
        // sw's lines only: in the whole suite the daemon also holds the earlier rows' sessions, which end too.
        let all = lines(w).filter { $0["session"] as? String == "sw" || ($0["type"] as? String).map { ["hello", "snapshot"].contains($0) } == true }
        check(all.filter { $0["type"] as? String == "ended" }.count == 1, "SW2 …only one: \(summary(all))")
        let afterEnd = all.drop { $0["type"] as? String != "ended" }.dropFirst()
        check(afterEnd.isEmpty, "SW2 …and nothing told of the ended program after it: \(summary(all))")
        check(!ev.text.contains("\"ended\""), "SW6 doz events --json carries no ended field (\(ev.text.suffix(300)))")
        ev.close()
    } else { check(false, "SW6 doz events started") }

    // SW5
    try? w.input.fileHandleForWriting.close()
    let code5 = w.exited(within: 5)
    check(code5 == 0, "SW5 stdin closed: exit 0 (\(code5.map(String.init) ?? "still running"))")
    w.close()

    // SW4
    guard let w4 = try? AttachedClient(t, ["sessions", "watch", "@mac", "--json"]) else { check(false, "SW4 watch started"); return }
    check(w4.wait(10) { lines($0).count >= 2 }, "SW4 a second watcher streams")
    let stop = t.run(["daemon", "stop"], timeout: 60)
    check(stop.code == 0, "SW4 doz daemon stop (\(stop.code))")
    let code4 = w4.exited(within: 20)
    check(code4 == 6, "SW4 the watcher exits 6 when the daemon stops (\(code4.map(String.init) ?? "still running")): \(w4.err.text.prefix(200))")
    w4.close()
    Thread.sleep(forTimeInterval: 2)
    check(!t.hostRunning, "SW4 …and no daemon was started again")

    // SW3
    guard let w3 = try? AttachedClient(t, ["sessions", "watch", "@mac", "--json"]) else { check(false, "SW3 watch started"); return }
    let code3 = w3.exited(within: 10)
    check(code3 == 6 && !w3.text.contains("hello"), "SW3 no daemon: exit 6, no hello (\(code3.map(String.init) ?? "still running")): \(w3.err.text.prefix(200))")
    w3.close()
    Thread.sleep(forTimeInterval: 1)
    check(!t.hostRunning, "SW3 …and no daemon was started")
    let ws = t.run(["sessions", "watch", "sandbox-name"], timeout: 30)
    check(ws.code == 64, "SW3 watch is for @mac only (\(ws.code))")
}
