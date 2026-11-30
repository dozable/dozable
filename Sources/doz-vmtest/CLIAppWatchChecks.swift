// 791 (W-F2), in `make test-cli-app`: the dashboard watches the app it was started for. A stand-in for the app is a
// sleeping child of this suite (`/bin/sleep`), never the menu bar app itself (a test never shows it); a "page" is a
// signed-in event stream opened over a raw socket.
//
//   w1. `doz ui --detach --no-open --for-app PID` → `ui status --json` names `startedFor` (that pid); the stand-in killed
//       → the dashboard asks itself to stop when unused and, no page open, stops; ui.log says why.
//   w2. A page open: the stand-in killed → `stopWhenUnused`, "1 page open" waiting, still running past the grace; the
//       page closed → it stops.
//   w3. Open in Browser (the app's `--run-action open-in-browser`, its pid the stand-in's through DOZ_TEST_FOR_APP_PID):
//       one `open` line in the browser seam, the dashboard started for that pid; killed → it stops.
//   w4. A relaunch adopts: started for stand-in 1, `--for-app` stand-in 2 against the running one moves the watch; stand-in
//       1 killed → nothing; stand-in 2 killed → it stops.
//   w5. Started by hand: an app's `--for-app` against it adopts nothing; the stand-in killed → it keeps running, never
//       asked to stop.
import Darwin
import Foundation

func cliAppWatchChecks(h: CLIHarness, base: URL, appRun: ([String], [String: String]) -> CLIRun) {
    print("cli: app W-F2 — the dashboard watches the app it was started for")
    func status() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: h.run(["ui", "status", "--json"], timeout: 15).outData)) as? [String: Any] ?? [:]
    }
    func running() -> Bool { status()["running"] as? Bool == true }
    func ownerPid() -> Int32? { ((status()["startedFor"] as? [String: Any])?["pid"] as? NSNumber)?.int32Value }
    func standIn() -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["600"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { check(false, "app w: a stand-in for the app (/bin/sleep): \(error)"); return nil }
        return p
    }
    func end(_ p: Process) { if p.isRunning { p.terminate() }; p.waitUntilExit() }
    func stopUI() {
        h.run(["ui", "stop"], timeout: 30)
        _ = h.waitFor(15) { !running() }
    }
    let uiLog = h.store.appendingPathComponent("ui.log")
    func logText() -> String { (try? String(contentsOf: uiLog, encoding: .utf8)) ?? "" }
    stopUI()

    // w1. started for a stand-in; killed; no page → stops.
    if let a = standIn() {
        let r = h.run(["ui", "--detach", "--no-open", "-q", "--for-app", String(a.processIdentifier)], timeout: 30)
        let st = status()
        let owner = st["startedFor"] as? [String: Any]
        check(r.code == 0 && st["running"] as? Bool == true && (owner?["pid"] as? NSNumber)?.int32Value == a.processIdentifier
              && owner?["app"] as? String == "sleep" && st["stopWhenUnused"] as? Bool == false,
              "app w1: ui --for-app PID → ui status --json names startedFor {app, pid}, not asked to stop (\(owner ?? [:]))")
        let text = h.run(["ui", "status"], timeout: 15).out
        check(text.contains("started for sleep (pid \(a.processIdentifier))"), "app w1: ui status says what it was started for")
        end(a)
        let stopped = h.waitFor(30) { !running() }
        check(stopped, "app w1: the app gone (killed), no page open → the dashboard stops by itself")
        check(logText().contains("which this dashboard was started for, is gone"), "app w1: ui.log says why it stopped")
        if !stopped { stopUI() }
    }

    // w2. a page open keeps it; closed → stops.
    if let a = standIn() {
        h.run(["ui", "--detach", "--no-open", "-q", "--for-app", String(a.processIdentifier)], timeout: 30)
        let page = UITestPage.open(h)
        check(page != nil, "app w2: a signed-in page of the dashboard (its event stream) is open")
        end(a)
        let asked = h.waitFor(10) { status()["stopWhenUnused"] as? Bool == true }
        let st = status()
        check(asked && (st["waiting"] as? [String]) == ["1 page open"],
              "app w2: the app gone with a page open → asked to stop when unused, waiting: \(st["waiting"] ?? "none")")
        Thread.sleep(forTimeInterval: 14)
        check(running(), "app w2: past the grace with the page open → still running (the page is in use)")
        page?.close()
        let stopped = h.waitFor(30) { !running() }
        check(stopped, "app w2: the page closed → it stops")
        if !stopped { stopUI() }
    }

    // w3. Open in Browser, the app's own path: started for the app.
    if let a = standIn() {
        let browserLog = base.appendingPathComponent("browser-w3.log").path
        let r = appRun(["--run-action", "open-in-browser"],
                       ["DOZ_TEST_BROWSER_LOG": browserLog, "DOZ_TEST_FOR_APP_PID": String(a.processIdentifier)])
        let opened = ((try? String(contentsOfFile: browserLog, encoding: .utf8)) ?? "").split(separator: "\n")
        check(r.code == 0 && opened.count == 1 && opened[0].hasPrefix("open http://127.0.0.1:"),
              "app w3: Open in Browser → one `open` line (\(opened.count))")
        check(ownerPid() == a.processIdentifier, "app w3: the dashboard Open in Browser started is started for the app (\(ownerPid() ?? 0))")
        end(a)
        let stopped = h.waitFor(30) { !running() }
        check(stopped, "app w3: the app gone, the browser's page never opened → it stops")
        if !stopped { stopUI() }
    }

    // w4. a relaunched app adopts it.
    if let a = standIn(), let b = standIn() {
        h.run(["ui", "--detach", "--no-open", "-q", "--for-app", String(a.processIdentifier)], timeout: 30)
        h.run(["ui", "--detach", "--no-open", "-q", "--for-app", String(b.processIdentifier)], timeout: 30)
        check(ownerPid() == b.processIdentifier, "app w4: --for-app against the running one → adopted (startedFor is the new pid)")
        end(a)
        Thread.sleep(forTimeInterval: 5)
        check(running() && status()["stopWhenUnused"] as? Bool == false, "app w4: the earlier app gone → nothing (the new one has it)")
        end(b)
        let stopped = h.waitFor(30) { !running() }
        check(stopped, "app w4: the adopting app gone → it stops")
        if !stopped { stopUI() }
    }

    // w5. started by hand: never adopted, never stopped this way.
    if let a = standIn() {
        h.run(["ui", "--detach", "--no-open", "-q"], timeout: 30)
        h.run(["ui", "--detach", "--no-open", "-q", "--for-app", String(a.processIdentifier)], timeout: 30)
        check(running() && status()["startedFor"] == nil, "app w5: a dashboard started by hand is not adopted by an app's --for-app")
        end(a)
        Thread.sleep(forTimeInterval: 14)
        check(running() && status()["stopWhenUnused"] as? Bool == false,
              "app w5: started by hand, the would-be app gone → still running, never asked to stop")
        stopUI()
    }
}

/// A page of the dashboard: signed in with a one-use link (`doz ui link --to-app`, into this suite's pipe) and holding
/// its event stream open on a raw socket until `close()` — a browser tab, as far as the dashboard can tell.
final class UITestPage {
    let fd: Int32
    private init(fd: Int32) { self.fd = fd }

    static func open(_ h: CLIHarness) -> UITestPage? {
        let link = h.run(["ui", "link", "--to-app"], timeout: 30).out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: link), let port = u.port, let frag = u.fragment, frag.hasPrefix("cap=") else { return nil }
        let cap = String(frag.dropFirst(4))
        let origin = "http://127.0.0.1:\(port)"
        guard let s = connect(port) else { return nil }
        let req = "POST /api/v1/session HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: \(origin)\r\nAuthorization: Bearer \(cap)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        guard send(s, req) else { Darwin.close(s); return nil }
        let answer = read(s, until: "\r\n\r\n", seconds: 10)
        Darwin.close(s)
        guard let line = answer.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("set-cookie:") }),
              let pair = line.dropFirst("set-cookie:".count).split(separator: ";").first else { return nil }
        let cookie = pair.trimmingCharacters(in: .whitespaces)
        guard let t = connect(port) else { return nil }
        guard send(t, "GET /api/v1/stream HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nCookie: \(cookie)\r\nAccept: text/event-stream\r\n\r\n"),
              read(t, until: "event: hello", seconds: 10).contains("event: hello") else { Darwin.close(t); return nil }
        return UITestPage(fd: t)
    }

    func close() { Darwin.close(fd) }

    private static func connect(_ port: Int) -> Int32? {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { Darwin.close(s); return nil }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return s
    }

    private static func send(_ s: Int32, _ text: String) -> Bool {
        let d = Array(text.utf8)
        return d.withUnsafeBytes { Darwin.send(s, $0.baseAddress, d.count, 0) } == d.count
    }

    private static func read(_ s: Int32, until marker: String, seconds: Int) -> String {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var got = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while !String(decoding: got, as: UTF8.self).contains(marker) {
            let n = recv(s, &buf, buf.count, 0)
            if n <= 0 { break }
            got.append(contentsOf: buf[0..<n])
        }
        return String(decoding: got, as: UTF8.self)
    }
}
