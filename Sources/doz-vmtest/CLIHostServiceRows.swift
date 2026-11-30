import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host`, 791e — services on this Mac (`doz service`), harmless programs only: a tiny HTTP service (perl, in
// a scratch folder, on a free loopback port), a shell logger, a FAKE launchctl (managed elsewhere) and a FAKE tailscale
// under DOZ_TEST_BREW_PREFIX (the tailnet mapping). Never a real launchd job, never a port in use on this Mac.
//
//  S1. add --mac with a token file (--env-file) on a free port, health http:/: it starts, the port answers, service ls shows
//      owner, port and state; the token's value is nowhere — ls --json, sessions --json, show, the store's files
//  S2. the session that added it ends: the service runs on; the daemon killed and started again: the same program runs on,
//      still kept (killed afterwards, the new daemon restarts it)
//  S3. kill -9 of its program: restarted (backoff, count, "what was lost"), in this Mac's Needs you; three failed health
//      checks restart it too
//  S4. service stop: never a crash — not restarted; start runs it again; a deploy window (pause --for): a death in it is not
//      restarted, and after it the service is started again
//  S5. a service with no port (a logger): allowed; its health is its process
//  S6. a workspace's service: listed under that workspace (ls --in W), its owner recorded for the group page; rolled up into
//      workspace show (text and --json)
//  S7. --tailnet: tailscale serve set when it starts and cleared when it is removed
//  S8. --launchd LABEL: managed elsewhere — shown with launchd's pid, never started or stopped
//  S9. Fenced by default: it binds its port and reads its folder; No fence is refused unless confirmed, then shown
//  S10. two services on one port: refused at add, naming the first; a port another program holds: refused, naming it
func cliHostServiceRows(_ t: CLIHarness, root: URL, work: URL, binary: String, started: (String) -> Void) {
    print("cli: services on this Mac (doz service)")
    // Its folder is outside the store (a service never runs from the store); removed at the end.
    let svc = URL(fileURLWithPath: root.path + "-svc").resolvingSymlinksInPath()
    let elsewhere = URL(fileURLWithPath: root.path + "-other").resolvingSymlinksInPath()
    // A Fenced service's home: scratch (a test's fence never gets the real one).
    let fenceHome = URL(fileURLWithPath: root.path + "-fhome").resolvingSymlinksInPath()
    for d in [svc, elsewhere, fenceHome] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    defer { for d in [svc, elsewhere, fenceHome] { try? FileManager.default.removeItem(at: d) } }
    let server = svc.appendingPathComponent("serve.pl")
    try? """
    use IO::Socket::INET;
    my $p = shift; my $dir = shift;
    my $s = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => $p, Listen => 5, ReuseAddr => 1) or die "bind: $!";
    $| = 1; print "up $p\\n";
    while (my $c = $s->accept) {
        my $l = <$c>; while (<$c>) { last if /^\\r?\\n$/ }
        my $code = (-e "$dir/sick") ? "500 Sick" : "200 OK";
        open(my $f, "<", "$dir/page.txt"); my $b = <$f> // "none\\n"; close $f;
        $b .= ($ENV{SVC_TOKEN} ? "token-set\\n" : "no-token\\n");
        print $c "HTTP/1.0 $code\\r\\nContent-Length: " . length($b) . "\\r\\n\\r\\n$b"; close $c;
    }
    """.write(to: server, atomically: true, encoding: .utf8)
    try? "page-from-the-folder\n".write(to: svc.appendingPathComponent("page.txt"), atomically: true, encoding: .utf8)
    // The token: a 0600 file OUTSIDE the service's folder.
    let token = "tok-\(UUID().uuidString.prefix(12))-secret"
    let tokenFile = root.appendingPathComponent("svc-token")
    FileManager.default.createFile(atPath: tokenFile.path, contents: Data((token + "\n").utf8), attributes: [.posixPermissions: 0o600])
    // A FAKE launchctl (only `print gui/UID/com.example.chat` answers: pid 4242) and a FAKE tailscale that records its argv.
    let fakes = root.appendingPathComponent("svc-fakes")
    let brew = fakes.appendingPathComponent("brew")
    let tsBin = brew.appendingPathComponent("opt/tailscale/bin")
    try? FileManager.default.createDirectory(at: tsBin, withIntermediateDirectories: true)
    let tsLog = fakes.appendingPathComponent("tailscale.log")
    for (n, body) in [("tailscale", "#!/bin/sh\necho \"$@\" >> \(tsLog.path)\nexit 0\n"), ("tailscaled", "#!/bin/sh\nexit 0\n")] {
        let p = tsBin.appendingPathComponent(n)
        try? body.write(to: p, atomically: true, encoding: .utf8)
        chmod(p.path, 0o755)
    }
    let launchctl = fakes.appendingPathComponent("launchctl")
    try? """
    #!/bin/sh
    case "$1 $2" in
      "print gui/\(getuid())/com.example.chat") printf 'gui/\(getuid())/com.example.chat = {\\n\\tstate = running\\n\\tpid = 4242\\n}\\n'; exit 0;;
    esac
    echo "fake launchctl: no such job" >&2; exit 113
    """.write(to: launchctl, atomically: true, encoding: .utf8)
    chmod(launchctl.path, 0o755)

    func list(_ extra: [String] = []) -> [ServiceRow] { t.json(["service", "ls"] + extra, ServiceList.self)?.services ?? [] }
    func row(_ n: String) -> ServiceRow? { list().first { $0.name == n } }
    func freePort() -> Int { TailscalePublish.freeLoopbackPort() ?? 47_000 + Int.random(in: 0..<1000) }
    func get(_ port: Int) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "--max-time", "3", "--noproxy", "*", "http://127.0.0.1:\(port)/"]
        let o = Pipe()
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        try? p.run()
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
    func newPid(_ n: String, from old: Int?, within s: Double = 10) -> Int? {
        var got: Int?
        _ = t.waitFor(s) {
            guard let x = row(n), x.state == "running", let p = x.pid, p != old else { return false }
            got = p
            return true
        }
        return got
    }

    // The daemon again with the fakes and a quick service tick.
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    let priorLaunchctl = t.env["DOZ_TEST_LAUNCHCTL"]
    t.env["DOZ_TEST_LAUNCHCTL"] = launchctl.path
    t.env["DOZ_TEST_BREW_PREFIX"] = brew.path
    t.env["DOZ_TEST_SERVICE_TICK"] = "0.5"
    let priorFenceHome = t.env["DOZ_TEST_FENCE_HOME"]
    t.env["DOZ_TEST_FENCE_HOME"] = fenceHome.path
    defer { t.env["DOZ_TEST_FENCE_HOME"] = priorFenceHome }
    defer { t.env["DOZ_TEST_SERVICE_TICK"] = nil }

    // M5 (791m): a restart whose folder moved is refused BEFORE anything ends — the agent left running, said in Needs you.
    let mv = URL(fileURLWithPath: root.path + "-m5").resolvingSymlinksInPath()
    try? FileManager.default.createDirectory(at: mv, withIntermediateDirectories: true)
    var m = t.run(["run", "@mac", "-d", "--unfenced", "--keep", "--session", "m5", "--folder", mv.path, "--", "/bin/sleep", "600"], timeout: 60)
    started("m5")
    let m5pid = t.json(["sessions", "@mac"], [SessionRow].self)?.first { $0.name == "m5" }?.pid
    try? FileManager.default.moveItem(at: mv, to: URL(fileURLWithPath: mv.path + "-moved"))
    m = t.run(["sessions", "restart", "@mac", "m5", "--yes", "-d"], timeout: 30)
    let after = t.json(["sessions", "@mac"], [SessionRow].self)?.first { $0.name == "m5" }
    check(m.code != 0 && m.err.contains("is gone (moved or removed): not restarted") && m.err.contains("find-conversation"),
          "M5 restart with its folder moved: refused, naming find-conversation (\(m.code) \(m.err.prefix(200)))")
    check(after?.ended == false && after?.pid == m5pid, "M5 …the agent is left running, the same pid (\(m5pid ?? -1) → \(after?.pid ?? -1))")
    check(t.run(["daemon", "status", "--json"]).out.contains("its folder or conversation is gone"), "M5 …in this Mac's Needs you")
    t.run(["sessions", "unkeep", "@mac", "m5"], timeout: 30)
    t.run(["sessions", "end", "@mac", "m5", "--yes"], timeout: 30)
    try? FileManager.default.removeItem(atPath: mv.path + "-moved")

    // The restart backoff short for these rows in the whole suite too (the daemons below start with it), as the services
    // loop has it: S3's second quick death otherwise waits the real 10 s.
    let priorBackoff = t.env["DOZ_TEST_KEEP_BACKOFF"]
    if priorBackoff == nil { t.env["DOZ_TEST_KEEP_BACKOFF"] = "0.2,0.4,0.6,0.8" }
    defer { t.env["DOZ_TEST_KEEP_BACKOFF"] = priorBackoff }
    // 791m — M6, M2, H3 with the FAKE claude on the sessions' PATH and the suite's scratch Claude folders.
    cliHostDriftRows(t, root: root, started: started)
    cliHostNetworkRows(t, root: root)

    // S1
    let p1 = freePort()
    var r = t.run(["service", "add", "web", "--mac", "--folder", svc.path, "--port", String(p1), "--health", "http:/",
                   "--env-file", "SVC_TOKEN=\(tokenFile.path)", "--", "/usr/bin/perl", server.path, String(p1), svc.path], timeout: 60)
    started(ServicePolicy.sessionName("web"))
    check(r.code == 0 && r.out.contains("web  running"), "S1 service add web --mac … --env-file: it starts (\(r.code) \(r.out.prefix(160)) \(r.err.prefix(200)))")
    check(t.waitFor(8) { get(p1).contains("page-from-the-folder") }, "S1 …the port answers (\(get(p1).prefix(60)))")
    check(get(p1).contains("token-set"), "S1 …the program has its token in its environment")
    let w = row("web")
    check(w?.owner == "mac" && w?.port == p1 && w?.state == "running" && w?.isolation == "fenced",
          "S1 service ls: owner, port, state, Fenced (\(w?.owner ?? "-") \(w?.port ?? -1) \(w?.state ?? "-") \(w?.isolation ?? "-"))")
    check(t.waitFor(6) { row("web")?.healthState == "ok" }, "S1 …its health ok (\(row("web")?.healthState ?? "none"))")
    var leaks: [String] = []
    for (what, out) in [("service ls --json", t.run(["service", "ls", "--json"]).out), ("service show", t.run(["service", "show", "web"]).out),
                        ("sessions @mac --json", t.run(["sessions", "@mac", "--json"]).out), ("daemon status --json", t.run(["daemon", "status", "--json"]).out)]
        where out.contains(token) { leaks.append(what) }
    if let e = FileManager.default.enumerator(atPath: root.path) {
        while let f = e.nextObject() as? String {
            let p = root.appendingPathComponent(f).path
            guard p != tokenFile.path, !p.contains("/mac-sockets"), let d = FileManager.default.contents(atPath: p), d.count < 8 << 20 else { continue }
            if String(decoding: d, as: UTF8.self).contains(token) { leaks.append(f) }
        }
    }
    check(leaks.isEmpty, "S1 …the token's value is nowhere: answers, argv shown, the store's files and logs (\(leaks))")

    // S2: the session that added a service ends; the service runs on.
    let p2 = freePort()
    r = t.run(["run", "@mac", "-d", "--unfenced", "--session", "starter", "--folder", work.path,
               "-e", "DOZ_STORE=\(t.env["DOZ_STORE"] ?? root.path)", "-e", "XDG_CONFIG_HOME=\(t.env["XDG_CONFIG_HOME"] ?? "")", "-e", "DOZ_TEST_GUARD=1",
               "--", "/bin/sh", "-c", "\(binary) service add fromstarter --mac --folder \(svc.path) --port \(p2) -- /usr/bin/perl \(server.path) \(p2) \(svc.path); sleep 600"], timeout: 60)
    started("starter")
    check(t.waitFor(15) { row("fromstarter")?.state == "running" }, "S2 a service added from a session (\(r.code) \(row("fromstarter")?.state ?? "none"))")
    t.run(["sessions", "end", "@mac", "starter", "--yes"], timeout: 30)
    Thread.sleep(forTimeInterval: 2)
    check(row("fromstarter")?.state == "running" && get(p2).contains("page-from"), "S2 …its session ended: the service runs on")
    started(ServicePolicy.sessionName("fromstarter"))
    // The daemon replaced (killed, then started again): the same program runs on, still kept.
    let webPid = row("web")?.pid
    if let d = t.hostPID() { kill(d, SIGKILL) }
    _ = t.waitFor(15) { !t.hostRunning }
    t.run(["daemon", "start"], timeout: 60)
    check(t.waitFor(15) { row("web")?.pid == webPid && row("web")?.state == "running" }, "S2 the daemon replaced: the same program runs on (\(webPid ?? -1) → \(row("web")?.pid ?? -1))")
    if let p = row("web")?.pid { kill(pid_t(p), SIGKILL) }
    check(newPid("web", from: webPid) != nil, "S2 …still kept: killed, the new daemon restarts it")

    // S3
    let pa = row("web")?.pid
    if let p = pa { kill(pid_t(p), SIGKILL) }
    let pb = newPid("web", from: pa)
    check(pb != nil && t.waitFor(5) { get(p1).contains("page-from") }, "S3 kill -9: restarted, the port answers again (\(pa ?? -1) → \(pb ?? -1))")
    check(t.waitFor(4) { (row("web")?.keep ?? "").contains("restarted") }, "S3 …its count said (\(row("web")?.keep ?? "none"))")
    let needs = t.run(["daemon", "status", "--json"]).out
    check(needs.contains("svc-web") && needs.contains("restarted"), "S3 …in this Mac's Needs you")
    FileManager.default.createFile(atPath: svc.appendingPathComponent("sick").path, contents: nil)
    let pc = newPid("web", from: pb, within: 15)
    try? FileManager.default.removeItem(at: svc.appendingPathComponent("sick"))
    check(pc != nil, "S3 three failed health checks: restarted (\(pb ?? -1) → \(pc ?? -1))")
    _ = t.waitFor(8) { row("web")?.healthState == "ok" }

    // S4
    r = t.run(["service", "stop", "web"], timeout: 30)
    check(r.code == 0 && r.out.contains("not restarted until"), "S4 service stop: said (\(r.out.prefix(160)))")
    Thread.sleep(forTimeInterval: 3)
    check(row("web")?.state == "stopped" && row("web")?.pid == nil, "S4 …a person's stop is no crash: stopped, not restarted (\(row("web")?.state ?? "none"))")
    r = t.run(["service", "start", "web"], timeout: 30)
    check(r.code == 0 && t.waitFor(8) { get(p1).contains("page-from") }, "S4 service start: running again (\(r.code))")
    r = t.run(["service", "pause", "web", "--for", "4s"], timeout: 30)
    check(r.code == 0 && row("web")?.state == "paused", "S4 pause --for 4s: paused (\(row("web")?.state ?? "none") \(r.err.prefix(120)))")
    let pd = row("web")?.pid
    if let p = pd { kill(pid_t(p), SIGKILL) }
    Thread.sleep(forTimeInterval: 2)
    check(row("web")?.pid == nil, "S4 …a death in the window is not restarted")
    check(newPid("web", from: pd, within: 12) != nil, "S4 …after the window it is started again (\(row("web")?.state ?? "none"))")

    // S5
    let logFile = svc.appendingPathComponent("memory.log")
    r = t.run(["service", "add", "logger", "--mac", "--folder", svc.path, "--", "/bin/sh", "-c", "while true; do date >> \(logFile.path); sleep 1; done"], timeout: 60)
    started(ServicePolicy.sessionName("logger"))
    check(r.code == 0 && row("logger")?.port == nil && row("logger")?.state == "running", "S5 a service with no port: allowed, running (\(r.code) \(r.err.prefix(160)))")
    check(t.waitFor(5) { ((try? String(contentsOf: logFile, encoding: .utf8)) ?? "").split(separator: "\n").count >= 2 }, "S5 …it does its work")

    // S6: a workspace's service.
    let brief = work.appendingPathComponent("svc-brief.md")
    try? "Two editors.\n".write(to: brief, atomically: true, encoding: .utf8)
    r = t.run(["workspace", "new", "diagrams", "--prompt-file", brief.path, "--folder", svc.path, "--no-room"], timeout: 60)
    check(r.code == 0, "S6 a workspace (\(r.code) \(r.err.prefix(200)))")
    let p6 = freePort()
    r = t.run(["service", "add", "editor-a", "--in", "diagrams", "--folder", svc.path, "--port", String(p6), "--", "/usr/bin/perl", server.path, String(p6), svc.path], timeout: 60)
    started(ServicePolicy.sessionName("editor-a"))
    let mine = list(["--in", "diagrams"])
    check(r.code == 0 && mine.map(\.name) == ["editor-a"] && mine.first?.owner == "diagrams", "S6 a workspace's service: listed under it, its owner recorded (\(mine.map(\.name)) \(r.err.prefix(160)))")
    r = t.run(["service", "add", "stray", "--in", "diagrams", "--folder", elsewhere.path, "--", "/bin/sleep", "60"], timeout: 30)
    check(r.code != 0 && r.err.contains("is not a folder of the workspace diagrams"), "S6 …a service runs from a folder of its owner (\(r.err.prefix(160)))")
    // 791 (S6): it rolls up into the workspace — `workspace show` (text and --json), which the workspace's page reads.
    r = t.run(["workspace", "show", "diagrams"], timeout: 30)
    let shownLine = r.out.split(separator: "\n").first { $0.hasPrefix("  services ") }.map(String.init) ?? ""
    check(r.code == 0 && shownLine.contains("editor-a") && shownLine.contains("port \(p6)") && !shownLine.contains("owner diagrams"),
          "S6 …workspace show lists it under services, its owner said once by the heading (\(shownLine))")
    let shownJSON = t.json(["workspace", "show", "diagrams"], WorkspaceDetail.self)
    check(shownJSON?.services?.map(\.name) == ["editor-a"] && shownJSON?.services?.first?.port == p6,
          "S6 …and in workspace show --json (\(shownJSON?.services?.map(\.name) ?? []))")

    // S7
    let p7 = freePort()
    r = t.run(["service", "add", "town", "--mac", "--folder", svc.path, "--port", String(p7), "--tailnet", "8443", "--", "/usr/bin/perl", server.path, String(p7), svc.path], timeout: 60)
    started(ServicePolicy.sessionName("town"))
    let set = (try? String(contentsOf: tsLog, encoding: .utf8)) ?? ""
    check(r.code == 0 && set.contains("serve --bg --yes --https=8443 http://127.0.0.1:\(p7)"), "S7 --tailnet: tailscale serve set at its start (\(set.suffix(120)))")
    check((row("town")?.tailnet ?? "").contains("8443"), "S7 …shown (\(row("town")?.tailnet ?? "none"))")
    r = t.run(["service", "rm", "town"], timeout: 30)
    let cleared = (try? String(contentsOf: tsLog, encoding: .utf8)) ?? ""
    check(r.code == 0 && cleared.contains("serve --https=8443 off") && row("town") == nil, "S7 …and cleared when it is removed (\(cleared.suffix(80)))")

    // S8
    r = t.run(["service", "add", "chat-server", "--mac", "--launchd", "com.example.chat"], timeout: 30)
    let ce = row("chat-server")
    check(r.code == 0 && ce?.state == "managed-elsewhere" && ce?.pid == 4242, "S8 --launchd: managed elsewhere, launchd's pid shown (\(ce?.state ?? "none") \(ce?.pid ?? -1))")
    r = t.run(["service", "stop", "chat-server"], timeout: 30)
    check(r.code != 0 && r.err.contains("never starts or stops it"), "S8 …never stopped by Dozable (\(r.err.prefix(140)))")
    r = t.run(["service", "start", "chat-server"], timeout: 30)
    check(r.code != 0 && r.err.contains("never starts or stops it"), "S8 …never started by Dozable")

    // S9: S1's service is Fenced and served its own folder's page on its port; No fence needs a confirmation.
    check(row("web")?.isolation == "fenced" && get(p1).contains("page-from-the-folder"), "S9 Fenced by default: it binds its port and reads its folder")
    r = t.run(["service", "add", "loose", "--mac", "--folder", svc.path, "--no-fence", "--", "/bin/sleep", "600"], timeout: 30)
    check(r.code != 0 && r.err.contains("No fence acts as you") && row("loose") == nil, "S9 No fence is refused unconfirmed (\(r.err.prefix(140)))")
    r = t.run(["service", "add", "loose", "--mac", "--folder", svc.path, "--no-fence", "--yes", "--", "/bin/sleep", "600"], timeout: 30)
    started(ServicePolicy.sessionName("loose"))
    check(r.code == 0 && row("loose")?.isolation == "unfenced" && r.out.contains("No fence"), "S9 …confirmed: No fence, named (\(r.out.prefix(120)))")

    // S10
    r = t.run(["service", "add", "clash", "--mac", "--folder", svc.path, "--port", String(p1), "--", "/bin/sleep", "60"], timeout: 30)
    check(r.code != 0 && r.err.contains("port \(p1) is the service web's") && row("clash") == nil, "S10 two services on one port: refused, naming the first (\(r.err.prefix(160)))")
    let held = Process()
    let ph = freePort()
    held.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    held.arguments = [server.path, String(ph), svc.path]
    held.standardOutput = FileHandle.nullDevice
    try? held.run()
    _ = t.waitFor(5) { !PortHolder.free(ph) }
    r = t.run(["service", "add", "clash2", "--mac", "--folder", svc.path, "--port", String(ph), "--", "/bin/sleep", "60"], timeout: 30)
    check(r.code != 0 && r.err.contains("port \(ph) is taken on this Mac by perl"), "S10 a port another program holds: refused, naming it (\(r.err.prefix(160)))")
    held.terminate()

    // 792 — S11 a relative program is found from its folder; S12 a failed add leaves nothing; S13 --cwd and logs.
    let sub = svc.appendingPathComponent("sub")
    try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let hello = sub.appendingPathComponent("hello.sh")
    try? "#!/bin/sh\npwd\necho hello-from-sub\necho Node.js v22.11.0\nexec /bin/sleep 600\n".write(to: hello, atomically: true, encoding: .utf8)
    chmod(hello.path, 0o755)
    r = t.run(["service", "add", "relp", "--mac", "--folder", svc.path, "--", "./sub/hello.sh"], timeout: 60)
    started(ServicePolicy.sessionName("relp"))
    let relp = t.json(["service", "show", "relp"], ServiceRow.self)
    check(r.code == 0 && relp?.state == "running" && relp?.command.first == hello.resolvingSymlinksInPath().path,
          "S11 a relative program is found from --folder, not from where doz ran (\(r.code) \(relp?.command.first ?? "none") \(r.err.prefix(160)))")
    r = t.run(["service", "add", "nothere", "--mac", "--folder", svc.path, "--", "./missing.sh"], timeout: 60)
    check(r.code != 0 && r.err.contains("no program at") && row("nothere") == nil, "S12 a missing relative program: refused, nothing recorded (\(r.err.prefix(160)))")
    r = t.run(["service", "add", "quick", "--mac", "--folder", svc.path, "--", "/bin/sh", "-c", "echo boom; exit 3"], timeout: 60)
    started(ServicePolicy.sessionName("quick"))
    check(r.code != 0 && r.err.contains("exited at once") && r.err.contains("was not added") && row("quick") == nil
          && t.json(["sessions", "@mac"], [SessionRow].self)?.contains { $0.name == "svc-quick" } != true,
          "S12 a service whose start fails is not added: no record, no session left (\(r.code) \(r.err.prefix(200)))")
    r = t.run(["service", "add", "cw", "--mac", "--folder", svc.path, "--cwd", "sub", "--", "./hello.sh"], timeout: 60)
    started(ServicePolicy.sessionName("cw"))
    check(r.code == 0 && row("cw")?.state == "running", "S13 --cwd sub: added and running (\(r.code) \(r.err.prefix(200)))")
    check(t.waitFor(8) { t.run(["service", "logs", "cw", "-n", "5"]).out.contains(sub.resolvingSymlinksInPath().path) },
          "S13 …it starts in the subfolder, and service logs shows what it printed (\(t.run(["service", "logs", "cw"]).out.suffix(200)))")
    let shown = t.run(["service", "show", "cw"]).out
    check(shown.contains("starts in:") && shown.contains("service logs cw"), "S13 …show names where it starts and points at logs (\(shown.suffix(200)))")
    check(t.run(["service", "logs", "nosuch"]).code != 0, "S13 …logs of no service: refused")

    // Every service removed (their programs ended, their records gone).
    for n in list().map(\.name) { t.run(["service", "rm", n], timeout: 30) }
    check(list().isEmpty, "every service removed")
    t.env["DOZ_TEST_LAUNCHCTL"] = priorLaunchctl
    t.env["DOZ_TEST_BREW_PREFIX"] = nil
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
}


/// 791m: a second holder refused at run, restart and the keeper (M6); a `/rename` carried into the restart (M2); a moved
/// folder's conversation re-discovered and resumed from its new folder (H3, the manager's runbook by hand).
func cliHostDriftRows(_ t: CLIHarness, root: URL, started: (String) -> Void) {
    let fm = FileManager.default
    let sessions = root.appendingPathComponent("claude-home").resolvingSymlinksInPath().path + "/sessions"
    let f6 = URL(fileURLWithPath: root.path + "-m6").resolvingSymlinksInPath()
    try? fm.createDirectory(at: f6, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: f6); try? fm.removeItem(atPath: f6.path + "-moved") }
    func row(_ s: String) -> SessionRow? { t.json(["sessions", "@mac"], [SessionRow].self)?.first { $0.name == s } }
    func holders() -> [String: [Int]] { ClaudeConversations.holders(sessions: sessions) }
    let id = UUID().uuidString.lowercased()
    var r = t.run(["run", "@mac", "-d", "--unfenced", "--keep", "--session", "m6a", "--folder", f6.path, "--", "claude", "--session-id", id, "--name", "town"], timeout: 60)
    started("m6a")
    check(r.code == 0 && t.waitFor(10) { holders()[id] != nil }, "M6 a kept fake claude holds its conversation (\(r.code) \(r.err.prefix(160)))")
    // M6 at run
    r = t.run(["run", "@mac", "-d", "--unfenced", "--session", "m6b", "--folder", f6.path, "--", "claude", "--resume", id], timeout: 60)
    check(r.code != 0 && r.err.contains("is open in another Claude (session m6a on this Mac)"), "M6 run into a held conversation: refused, naming the holder (\(r.code) \(r.err.prefix(200)))")
    // M6 at restart: a second holder by hand (a stand-in process recorded as holding it)
    let other = Process()
    other.executableURL = URL(fileURLWithPath: "/bin/sleep")
    other.arguments = ["300"]
    try? other.run()
    let op = Int(other.processIdentifier)
    try? "{\"pid\":\(op),\"sessionId\":\"\(id)\"}".write(toFile: sessions + "/\(op).json", atomically: true, encoding: .utf8)
    let pid0 = row("m6a")?.pid
    r = t.run(["sessions", "restart", "@mac", "m6a", "--yes", "-d"], timeout: 30)
    check(r.code != 0 && r.err.contains("open in another Claude (process \(op))") && row("m6a")?.pid == pid0,
          "M6 restart into a held conversation: refused, it is left running (\(r.code) \(r.err.prefix(200)))")
    // M6 the keeper: killed while the other holds it → waits held-elsewhere; the other lets go → restarted
    if let p = pid0 { kill(pid_t(p), SIGKILL) }
    check(t.waitFor(20) { row("m6a")?.keep?.waiting == "held-elsewhere" }, "M6 the keeper waits as held-elsewhere (\(row("m6a")?.keep?.waitingWhy ?? "nil"))")
    other.terminate(); other.waitUntilExit()
    try? fm.removeItem(atPath: sessions + "/\(op).json")
    check(t.waitFor(40) { row("m6a")?.ended == false && row("m6a")?.pid != pid0 }, "M6 …the other let go: restarted into its conversation")
    check(t.waitFor(10) { holders()[id] != nil }, "M6 …and it holds it again")
    // M2: Claude shows another name (a /rename): the restart carries it
    if let p = row("m6a")?.pid {
        try? "{\"pid\":\(p),\"sessionId\":\"\(id)\",\"name\":\"planner\",\"nameSource\":\"user\",\"status\":\"idle\"}"
            .write(toFile: sessions + "/\(p).json", atomically: true, encoding: .utf8)
    }
    r = t.run(["sessions", "restart", "@mac", "m6a", "--yes", "-d", "--json"], timeout: 30)
    check(r.code == 0 && r.out.contains("--name planner") && !r.out.contains("--name town"), "M2 a /rename is kept across the restart (\(r.out.prefix(300)) \(r.err.prefix(160)))")
    // H3: the folder moved — find its conversation, resume it from the new folder
    let moved = f6.path + "-moved"
    try? fm.moveItem(atPath: f6.path, toPath: moved)
    r = t.run(["sessions", "find-conversation", "@mac", "m6a", "--folder", moved, "--json"], timeout: 30)
    let found = (try? HostWire.decoder.decode(ClaudeConversations.Listing.self, from: Data(r.out.utf8)))?.candidates ?? []
    check(r.code == 0 && found.first?.id == id, "H3 find-conversation lists its conversation, newest first (\(found.map(\.id)) \(r.out.prefix(400)) \(r.err.prefix(160)))")
    check(t.run(["sessions", "find-conversation", "@mac", "m6a"]).out.contains("resume one: doz sessions restart @mac m6a --conversation ID")
          || t.run(["sessions", "find-conversation", "@mac", "m6a"]).out.contains("--conversation ID"), "H3 …and says how to resume one")
    r = t.run(["sessions", "restart", "@mac", "m6a", "--conversation", id, "--folder", moved, "--yes", "-d", "--json"], timeout: 30)
    check(r.code == 0 && r.out.contains("--resume \(id)") && r.out.contains("copied for its new folder"),
          "H3 restart --conversation ID --folder NEW resumes it there (\(r.code) \(r.out.prefix(240)) \(r.err.prefix(200)))")
    check(row("m6a")?.folder == moved && row("m6a")?.ended == false, "H3 …its folder is the new one and it runs (\(row("m6a")?.folder ?? "nil"))")
    r = t.run(["sessions", "restart", "@mac", "m6a", "--conversation", "not-an-id", "--yes", "-d"], timeout: 30)
    check(r.code != 0 && r.err.contains("is not a conversation id"), "H3 a bad id is refused before anything ends")
    t.run(["sessions", "unkeep", "@mac", "m6a"], timeout: 30)
    t.run(["sessions", "end", "@mac", "m6a", "--yes"], timeout: 30)
}


/// 791m (N1–N4): the daemon's network probes live — DNS or the model's API failing in a live login is "network trouble since
/// HH:MM" in daemon status (text and --json), a doctor row and this Mac's Needs you; passing again clears it; nothing is
/// restarted for it. The seams `DOZ_TEST_HEALTH_DNS`/`_API` as `file:` switches flip it while the daemon runs.
func cliHostNetworkRows(_ t: CLIHarness, root: URL) {
    let dnsFile = root.appendingPathComponent("health-dns").path
    let apiFile = root.appendingPathComponent("health-api").path
    try? "ok".write(toFile: dnsFile, atomically: true, encoding: .utf8)
    try? "ok".write(toFile: apiFile, atomically: true, encoding: .utf8)
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    t.env["DOZ_TEST_HEALTH_DNS"] = "file:" + dnsFile
    t.env["DOZ_TEST_HEALTH_API"] = "file:" + apiFile
    t.env["DOZ_TEST_HEALTH_INTERVAL"] = "1"
    defer { for k in ["DOZ_TEST_HEALTH_DNS", "DOZ_TEST_HEALTH_API", "DOZ_TEST_HEALTH_INTERVAL"] { t.env[k] = nil } }
    var r = t.run(["run", "@mac", "-d", "--unfenced", "--keep", "--session", "net1", "--folder", root.path, "--", "/bin/sleep", "600"], timeout: 60)
    let pid = t.json(["sessions", "@mac"], [SessionRow].self)?.first { $0.name == "net1" }?.pid
    func st() -> HostStatus? { t.json(["daemon", "status"], HostStatus.self) }
    check(r.code == 0 && t.waitFor(15) { st()?.health?.verdict == "working" }, "N1 the probes run in the daemon: working (\(st()?.health?.words ?? "nil"))")
    try? "fail".write(toFile: dnsFile, atomically: true, encoding: .utf8)
    check(t.waitFor(15) { st()?.health?.troubleLine != nil }, "N2 DNS fails: network trouble (\(st()?.health?.words ?? "nil"))")
    r = t.run(["daemon", "status"])
    check(r.out.contains("network: network trouble since ") && r.out.contains("DNS does not answer"), "N2 …daemon status says since when (\(r.out.prefix(300)))")
    check(st()?.health?.since != nil, "N2 …and --json carries since")
    check((st()?.needsYou ?? []).contains { $0.kind == "health.network-trouble" }, "N2 …in this Mac's Needs you")
    r = t.run(["doctor"], timeout: 60)
    check(r.out.contains("network") && r.out.contains("network trouble since"), "N2 …a doctor row (\(r.out.split(separator: "\n").filter { $0.contains("network") }.prefix(2)))")
    try? "ok".write(toFile: dnsFile, atomically: true, encoding: .utf8)
    try? "fail".write(toFile: apiFile, atomically: true, encoding: .utf8)
    check(t.waitFor(15) { st()?.health?.words.contains("the model's API does not answer") == true }, "N3 the API fails: network trouble (\(st()?.health?.words ?? "nil"))")
    try? "ok".write(toFile: apiFile, atomically: true, encoding: .utf8)
    check(t.waitFor(15) { st()?.health?.verdict == "working" && !(st()?.needsYou ?? []).contains { $0.kind == "health.network-trouble" } },
          "N3 …passing again clears it, and its Needs you")
    check(t.json(["sessions", "@mac"], [SessionRow].self)?.first { $0.name == "net1" }?.pid == pid, "N4 nothing was restarted for it (the same pid)")
    t.run(["sessions", "unkeep", "@mac", "net1"], timeout: 30)
    t.run(["sessions", "end", "@mac", "net1", "--yes"], timeout: 30)
}
