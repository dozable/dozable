import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-group` (the cli-workspace suite with CLI_WORKSPACE_ROWS=group) — workspace groups, one level on this Mac,
// through the real signed doz, its daemon and the chat server it runs; no VM, nothing started (the agents are recorded,
// never run). The peer's shape: the group studio = engine (managed by isodiag), town and switch (no manager), gm the group
// manager.
//
//  GR1 (G1)  group new studio --manager gm engine town switch: gm Fenced, "no superadmin", in words — no "unfenced", no "bot"
//  GR2 (G2)  a second group refused for engine, naming studio (exit 4); a group named like a workspace refused
//  GR3 (G3, G5) gm in each member's main room (chat who); the group room #studio holds gm and isodiag; group show says who
//            watches each member (isodiag for engine, gm for town and switch)
//  GR4 (G4)  --as studio/gm: workspace show and journal of a member answered; worker add in engine refused (9, naming the
//            permission); a workspace outside the group refused; group add refused (Dozable's own)
//  GR5 (G6)  a health notice in town is posted in #town, which gm is in; town's "manager" notices go to gm (--dry-run --to)
//  GR6 (G7)  permissions grant ana manager --group studio: why ana worker.start in town → allow; a workspace grant in engine wins
//  GR7 (G8)  superadmin by gm's token refused naming who may; by you: granted
//  GR8 (G9)  group remove studio town: town's record byte-identical, gm out of #town; engine and switch keep their seats
//  GR9 (G11) service add --group studio from a folder outside refused (65, naming the group's folder and its members); from
//            a member's folder added (Fenced, --no-start); schedule add --group studio --to gm added; --to isodiag refused
//  GR10      group ls and show with the daemon stopped: answered, no daemon starts
//  GR11      group rm refused while it owns a service or a schedule; then rm --release-members: the members untouched
func cliWorkspaceGroupRows(_ h: CLIHarness, root: URL, store: DozableStore, started: inout Set<String>) {
    print("cli: workspace groups — one level on this Mac, no VM, nothing started")
    let fm = FileManager.default
    let ws = WorkspaceStore(store: store)
    // The members' folders: outside the store (a service never runs from it), removed at the end.
    let folders = URL(fileURLWithPath: root.path + "-gr")
    try? fm.createDirectory(at: folders, withIntermediateDirectories: true)
    // Who runs doz here is the person, not a Claude Code tool shell (the rows that need the marker set it).
    let marker = (h.env["CLAUDECODE"], h.env["CLAUDE_CODE_SESSION_ID"])
    h.env["CLAUDECODE"] = nil
    h.env["CLAUDE_CODE_SESSION_ID"] = nil
    defer {
        try? fm.removeItem(at: folders)
        h.env["CLAUDECODE"] = marker.0
        h.env["CLAUDE_CODE_SESSION_ID"] = marker.1
    }
    func folder(_ n: String) -> String {
        let p = WorkspaceStore.resolved(folders.appendingPathComponent(n).path)
        try? fm.createDirectory(atPath: p, withIntermediateDirectories: true)
        return p
    }
    func sha(_ w: String) -> String { (try? Data(contentsOf: URL(fileURLWithPath: ws.folder(w) + "/workspace.json"))).map(WorkspaceStore.sha256) ?? "" }
    func roomsOf(_ who: String) -> [String] {
        let r = h.run(["chat", "who", "--json"])
        let rows = ((try? JSONSerialization.jsonObject(with: r.outData)) as? [[String: Any]]) ?? []
        return (rows.first { $0["name"] as? String == who }?["rooms"] as? [String]) ?? []
    }
    let brief = root.appendingPathComponent("gr-brief.md").path
    try? "The group's work.\n".write(toFile: brief, atomically: true, encoding: .utf8)

    // The daemon with the stub agent in the group manager's place (GR12: no claude), a scratch fence home — set before any
    // agent is made (the memory keychain is the daemon's own).
    h.run(["daemon", "stop"], timeout: 60)
    _ = h.waitFor(20) { !h.hostRunning }
    let fenceHome = URL(fileURLWithPath: folders.path + "/fence-home")
    try? fm.createDirectory(at: fenceHome, withIntermediateDirectories: true)
    h.env["DOZ_TEST_FENCE_HOME"] = fenceHome.path
    h.env["DOZ_TEST_MAC_PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    h.env[StubAgent.variable] = "1"
    defer { h.run(["sessions", "end", "@mac", "studio", "--yes"], timeout: 30); h.env[StubAgent.variable] = nil }
    var r = h.run(["chat", "on", "--name", "ada"], timeout: 60)
    check(r.code == 0, "GR0 chat on (\(r.code) \(r.err.prefix(160)))")
    for b in ["gm", "isodiag", "ana", "ed"] {
        r = h.run(["agent", "new", b, "--agent", "claude-code", "--isolation", "fenced", "--deliver", "poll"], timeout: 60)
        check(r.code == 0, "GR0 agent new \(b) (\(r.code) \(r.err.prefix(160)))")
    }
    r = h.run(["workspace", "new", "engine", "--prompt-file", brief, "--folder", folder("engine"), "--manager", "isodiag"], timeout: 60)
    check(r.code == 0, "GR0 workspace new engine --manager isodiag (\(r.code) \(r.err.prefix(200)))")
    for w in ["town", "switch", "outside"] {
        r = h.run(["workspace", "new", w, "--prompt-file", brief, "--folder", folder(w)], timeout: 60)
        check(r.code == 0, "GR0 workspace new \(w) (\(r.code) \(r.err.prefix(200)))")
    }
    let before = ["engine": sha("engine"), "town": sha("town"), "switch": sha("switch")]

    // GR1 (G1)
    r = h.run(["group", "new", "studio", "--manager", "gm", "--folder", folder("studio-own"), "engine", "town", "switch"], timeout: 90)
    check(r.code == 0, "GR1 group new studio --manager gm engine town switch (\(r.code) \(r.err.prefix(200)))")
    check(r.out.contains("gm · Fenced · no superadmin"), "GR1 …gm Fenced, no superadmin, in words (\(r.out.prefix(300)))")
    check(!r.out.lowercased().contains("unfenced") && !r.out.lowercased().contains("bot"), "GR1 …no \"unfenced\", no \"bot\" on screen")
    let shown = h.json(["group", "show", "studio"], GroupDetail.self)
    check(shown?.manager?.isolation == "fenced" && shown?.manager?.trusted == false && shown?.members.map(\.workspace) == ["engine", "town", "switch"],
          "GR1 group show --json: fenced, not trusted, the three members")
    check(["engine": sha("engine"), "town": sha("town"), "switch": sha("switch")] == before, "GR1 …no member's record changed")

    // GR2 (G2)
    r = h.run(["group", "new", "other"], timeout: 60)
    check(r.code == 0, "GR2 group new other (\(r.code))")
    r = h.run(["group", "add", "other", "engine"], timeout: 60)
    check(r.code == 4 && r.err.contains("in the group studio already"), "GR2 engine to a second group: refused, naming studio (\(r.code) \(r.err.prefix(200)))")
    r = h.run(["group", "new", "town"], timeout: 60)
    check(r.code != 0 && r.err.contains("workspace's name"), "GR2 a group named like a workspace: refused (\(r.code) \(r.err.prefix(160)))")
    h.run(["group", "rm", "other"], timeout: 60)

    // GR3 (G3, G5)
    let gmRooms = roomsOf("gm")
    check(["engine", "town", "switch"].allSatisfy(gmRooms.contains), "GR3 gm's seat in each member's main room (\(gmRooms))")
    check(gmRooms.contains("studio") && roomsOf("isodiag").contains("studio"), "GR3 the group room #studio holds gm and isodiag")
    check(!roomsOf("gm").contains("outside"), "GR3 …and gm is in no other workspace's room")
    let text = h.run(["group", "show", "studio"]).out
    check(text.contains("engine: watched by isodiag (its manager)") && text.contains("town: watched by gm (the group manager — town has no manager)")
          && text.contains("switch: watched by gm (the group manager"), "GR3 group show says who watches each member (\(text.prefix(600)))")

    // GR4 (G4)
    r = h.run(["--as", "studio/gm", "workspace", "show", "town"], timeout: 60)
    check(r.code == 0, "GR4 --as studio/gm workspace show town: answered (\(r.code) \(r.err.prefix(200)))")
    r = h.run(["--as", "studio/gm", "workspace", "journal", "engine"], timeout: 60)
    check(r.code == 0 || r.err.contains("no run"), "GR4 --as studio/gm workspace journal engine: not refused by the gate (\(r.code) \(r.err.prefix(200)))")
    r = h.run(["--as", "studio/gm", "worker", "add", "engine", "helper", "--task", "x"], timeout: 60)
    check(r.code == 9 && r.err.contains("worker.start"), "GR4 --as studio/gm worker add engine: refused, naming worker.start (\(r.code) \(r.err.prefix(200)))")
    r = h.run(["--as", "studio/gm", "workspace", "show", "outside"], timeout: 60)
    check(r.code == 9, "GR4 --as studio/gm workspace show outside (not a member): refused (\(r.code) \(r.err.prefix(200)))")
    r = h.run(["--as", "studio/gm", "group", "add", "studio", "outside"], timeout: 60)
    check(r.code == 9 && r.err.contains("Dozable's own"), "GR4 --as studio/gm group add: Dozable's own (\(r.code) \(r.err.prefix(200)))")

    // GR5 (G6)
    r = h.run(["workspace", "feeds", "town", "--emit", "health.crashed", "--severity", "warning", "--text", "helper crashed (test)"], timeout: 60)
    check(r.code == 0 && r.out.contains("posted"), "GR5 a health notice in town: posted (\(r.code) \(r.out.prefix(160)) \(r.err.prefix(160)))")
    let read = h.run(["chat", "read", "town", "--last", "20"]).out
    check(read.contains("helper crashed (test)") && roomsOf("gm").contains("town"), "GR5 …in #town, which gm is in and reads")
    r = h.run(["workspace", "feeds", "town", "--dry-run", "--kind", "health.crashed", "--json"], timeout: 60)
    check(r.code == 0, "GR5 feeds town --dry-run answered (\(r.code))")

    // GR6 (G7)
    r = h.run(["permissions", "grant", "ana", "manager", "--group", "studio"], timeout: 60)
    check(r.code == 0 && r.out.contains("in the group studio"), "GR6 grant ana manager --group studio (\(r.code) \(r.out.prefix(160)) \(r.err.prefix(160)))")
    r = h.run(["permissions", "grant", "ana", "worker", "--in", "engine"], timeout: 60)
    check(r.code == 0, "GR6 grant ana worker --in engine (\(r.code) \(r.err.prefix(160)))")
    r = h.run(["why", "ana", "worker.start", "--in", "town"], timeout: 60)
    check(r.code == 0 && r.out.contains("→ allow"), "GR6 why ana worker.start --in town → allow (\(r.out.suffix(200)))")
    r = h.run(["why", "ana", "worker.start", "--in", "engine"], timeout: 60)
    check(r.code == 0 && r.out.contains("worker (engine)") && !r.out.contains("→ allow"), "GR6 …in engine the workspace's grant wins (\(r.out.suffix(300)))")

    // GR7 (G8)
    r = h.run(["--as", "studio/gm", "permissions", "grant", "ed", "superadmin", "--everywhere"], timeout: 60)
    check(r.code == 9 && r.err.contains("only you"), "GR7 superadmin by gm's token: refused, naming who may (\(r.code) \(r.err.prefix(200)))")
    r = h.run(["permissions", "grant", "ed", "superadmin", "--everywhere"], timeout: 60)
    check(r.code == 0 && !r.out.contains("given by"), "GR7 superadmin by you at a terminal: granted, yours (\(r.code) \(r.out.prefix(200)) \(r.err.prefix(200)))")
    h.run(["permissions", "revoke", "ed", "superadmin", "--everywhere"], timeout: 60)
    // A No-fence agent on your socket (Claude Code's marker): it is you to Dozable — granted, and recorded as given by it.
    h.env["CLAUDECODE"] = "1"
    h.env["CLAUDE_CODE_SESSION_ID"] = "1a2b3c4d-0000-4000-8000-000000000000"
    r = h.run(["permissions", "grant", "ed", "superadmin", "--everywhere"], timeout: 60)
    h.env["CLAUDECODE"] = nil
    h.env["CLAUDE_CODE_SESSION_ID"] = nil
    check(r.code == 0 && r.out.contains("given by a Claude Code agent (session 1a2b3c4d) for you"),
          "GR7 superadmin by a No-fence agent: granted, recorded as given by that agent for you (\(r.code) \(r.out.prefix(240)) \(r.err.prefix(200)))")
    let done = h.run(["daemon", "done-for-you"], timeout: 60).out
    check(done.contains("granted ed superadmin"), "GR7 …in Done for you (\(done.prefix(300)))")
    h.run(["permissions", "revoke", "ed", "superadmin", "--everywhere"], timeout: 60)

    // GR8 (G9)
    let townBefore = sha("town")
    r = h.run(["group", "remove", "studio", "town"], timeout: 60)
    check(r.code == 0, "GR8 group remove studio town (\(r.code) \(r.err.prefix(160)))")
    check(sha("town") == townBefore, "GR8 …town's record byte-identical")
    check(h.waitFor(10) { !roomsOf("gm").contains("town") }, "GR8 …gm is out of #town")
    check(roomsOf("gm").contains("engine") && roomsOf("gm").contains("switch"), "GR8 …and keeps its seats in engine and switch")

    // GR9 (G11)
    r = h.run(["service", "add", "web", "--group", "studio", "--folder", folder("elsewhere-dir"), "--no-start", "--", "/bin/sleep", "600"], timeout: 60)
    check(r.code == 65 && r.err.contains("neither the group studio's own folder"), "GR9 a group service outside the group's folders: refused, saying why (\(r.code) \(r.err.prefix(240)))")
    r = h.run(["service", "add", "web", "--group", "studio", "--folder", folder("switch"), "--no-start", "--", "/bin/sleep", "600"], timeout: 60)
    check(r.code == 0 && r.out.contains("owner the group studio") && r.out.contains("Fenced"), "GR9 …from a member's folder: added, Fenced (\(r.code) \(r.out.prefix(200)) \(r.err.prefix(200)))")
    r = h.run(["schedule", "add", "tick", "--group", "studio", "--to", "isodiag", "--every", "3m", "--prompt", "status?"], timeout: 60)
    check(r.code != 0 && r.err.contains("its group manager, gm"), "GR9 a group schedule to anyone but gm: refused (\(r.code) \(r.err.prefix(200)))")
    r = h.run(["schedule", "add", "tick", "--group", "studio", "--to", "gm", "--every", "3m", "--prompt", "status?"], timeout: 60)
    check(r.code == 0 && r.out.contains("owner the group studio"), "GR9 schedule add tick --group studio --to gm (\(r.code) \(r.out.prefix(200)) \(r.err.prefix(200)))")
    let ls = h.run(["group", "show", "studio"]).out
    check(ls.contains("service web") && ls.contains("schedule tick → gm"), "GR9 group show lists its service and schedule")

    // GR12 — the group manager running: start (kept, in the group room), bound when it runs, stop (unkept); an earlier
    // record of its session's name never blocks it; a refused lifecycle write says who may. The daemon again with the stub
    // agent in the manager's place (no claude), a scratch fence home.
    func session(_ s: String) -> SessionRow? { h.sessions("@mac").first { $0.name == s } }
    // An earlier session named like the manager's, of another mode, ended: it must not block the start.
    r = h.run(["run", "@mac", "-d", "--unfenced", "--session", "studio", "--folder", folder("clash"), "--", "/bin/sleep", "600"], timeout: 60)
    check(r.code == 0, "GR12 an unfenced session named studio (\(r.code) \(r.err.prefix(160)))")
    h.run(["sessions", "end", "@mac", "studio", "--yes"], timeout: 30)
    r = h.run(["group", "start", "studio"], timeout: 120)
    started.insert("studio")
    check(r.code == 0 && r.out.contains("was replaced"), "GR12 group start studio: the earlier record replaced, said (\(r.code) \(r.out.suffix(300)) \(r.err.prefix(300)))")
    check(h.waitFor(20) { session("studio").map { !$0.ended } ?? false }, "GR12 …gm runs in the session studio on this Mac")
    check(session("studio")?.keep != nil, "GR12 …kept")
    check(h.run(["group", "show", "studio"]).out.contains("· running"), "GR12 group show: gm running")
    check(roomsOf("gm").contains("studio"), "GR12 …gm in the group room")
    // 794 (B1): gm (a Claude Code agent made on poll) is reached by inbox in the session it was started in — said.
    let gmShown = h.json(["agent", "show", "gm"], BotDetail.self)
    check(gmShown?.deliver == "inbox" && gmShown?.session == "studio" && r.out.contains("a Claude Code session never polls"),
          "GR12 …gm reached by inbox in its session studio, said (\(gmShown?.deliver ?? "?") \(gmShown?.session ?? "-"))")
    let pid1 = session("studio")?.pid
    r = h.run(["group", "start", "studio"], timeout: 60)
    check(r.code == 0 && r.out.contains("running already: bound") && session("studio")?.pid == pid1, "GR12 start again: bound, nothing started (same pid)")
    r = h.run(["--as", "studio/gm", "workspace", "stop", "switch"], timeout: 60)
    check(r.code == 9 && r.err.contains("by you, a superadmin") && r.err.contains("doz permissions grant gm agent.stop=allow --in switch"),
          "GR12 a lifecycle write as studio/gm: refused, saying who may and the grant (\(r.code) \(r.out.suffix(200)) \(r.err.suffix(400)))")
    r = h.run(["group", "stop", "studio"], timeout: 90)
    check(r.code == 0 && h.waitFor(20) { session("studio")?.ended ?? true }, "GR12 group stop studio: ended (\(r.code) \(r.err.prefix(200)))")
    check(session("studio")?.keep == nil && h.run(["group", "show", "studio"]).out.contains("· stopped"), "GR12 …not kept, shown stopped (never a crash)")
    r = h.run(["group", "add", "studio", "town"], timeout: 60)
    check(r.out.contains("doz group start studio"), "GR12 group add says how to run the manager, starting nothing")

    // GR13 (G14–G16) — promote, then split with the daemon killed right after the agents moved: finished at its next start,
    // nothing done twice; the moved helpers keep their pids.
    r = h.run(["workspace", "start", "engine"], timeout: 120)
    started.insert("engine")
    check(r.code == 0, "GR13 workspace start engine (isodiag, the stub) (\(r.code) \(r.err.prefix(200)))")
    for (n, t) in [("isoeditor", "edit"), ("isomotion", "animate")] {
        r = h.run(["worker", "add", "engine", n, "--task", t], timeout: 120)
        check(r.code == 0, "GR13 worker add engine \(n) (\(r.code) \(r.err.prefix(200)))")
    }
    func placeOf(_ w: String, _ n: String) -> String? {
        h.json(["workspace", "show", w], WorkspaceDetail.self)?.agents.first { $0.name == n }?.place.replacingOccurrences(of: "@mac/", with: "")
    }
    let editorSession = placeOf("engine", "isoeditor") ?? "?", motionSession = placeOf("engine", "isomotion") ?? "?"
    for s in [editorSession, motionSession] { started.insert(s) }
    _ = h.waitFor(20) { session(editorSession)?.pid != nil && session(motionSession)?.pid != nil }
    let pids = [session(editorSession)?.pid, session(motionSession)?.pid]
    r = h.run(["helper", "promote", "engine", "isodiag", "--directs", "isoeditor,isomotion"], timeout: 60)
    check(r.code == 0 && r.out.contains("isodiag directs 2 helpers"), "GR13 (G14) helper promote: \"directs 2 helpers\" (\(r.out.prefix(160)) \(r.err.prefix(160)))")
    check([session(editorSession)?.pid, session(motionSession)?.pid] == pids, "GR13 (G14) …no pid changed")
    r = h.run(["group", "split", "studio", "engine", "--lead", "isodiag", "--as", "engine2", "--dry-run"], timeout: 60)
    let shaLine = r.out.split(separator: "\n").first { $0.contains("plan ") && $0.trimmingCharacters(in: .whitespaces).hasPrefix("plan ") }
    let planSha = shaLine.map { String($0.trimmingCharacters(in: .whitespaces).dropFirst(5)) } ?? ""
    check(r.code == 0 && r.out.contains("moves (the same sessions") && planSha.count == 12 && !h.run(["workspace", "ls"]).out.contains("engine2"),
          "GR13 (G15) split --dry-run: the plan first, nothing made (\(r.out.prefix(300)))")
    // The daemon again, told to die right after the agents moved (a guarded run's seam).
    h.run(["daemon", "stop"], timeout: 60)
    _ = h.waitFor(20) { !h.hostRunning }
    h.env["DOZ_TEST_SPLIT_DIE_AFTER"] = "moved"
    r = h.run(["group", "split", "studio", "engine", "--lead", "isodiag", "--as", "engine2", "--if-plan", planSha], timeout: 90)
    h.env["DOZ_TEST_SPLIT_DIE_AFTER"] = nil
    // The client's request is replayed to the next daemon it starts (the same request id), which finishes the split from
    // its intent first: the answer may then be the refusal of a split already done.
    let daemonLog = (try? String(contentsOfFile: store.root.path + "/daemon.log", encoding: .utf8)) ?? ""
    check(daemonLog.contains("test: dying after split step moved") && daemonLog.contains("finishing the split of engine into engine2"),
          "GR13 (G16) the daemon died right after the agents moved, and the next one finished the split from its intent (\(r.code))")
    _ = h.run(["daemon", "start"], timeout: 60)
    check(h.waitFor(30) { !FileManager.default.fileExists(atPath: GroupStore(store: store).folder("studio") + "/pending.json") }, "GR13 (G16) …the intent gone")
    // The same split asked again: finished by the daemon, said so, exit 0 — never "engine2 is taken".
    r = h.run(["group", "split", "studio", "engine", "--lead", "isodiag", "--as", "engine2", "--if-plan", planSha], timeout: 60)
    check(r.code == 0 && r.out.contains("finished by the daemon") && !r.err.contains("is taken"),
          "GR13 (G16-F1) the interrupted split asked again: \"finished by the daemon\", exit 0 (\(r.code) \(r.out.suffix(200)) \(r.err.prefix(200)))")
    let e2 = h.json(["workspace", "show", "engine2"], WorkspaceDetail.self)
    check(Set(e2?.agents.map(\.name) ?? []) == ["isodiag", "isoeditor", "isomotion"] && !(h.json(["workspace", "show", "engine"], WorkspaceDetail.self)?.agents.contains { $0.name == "isoeditor" } ?? true),
          "GR13 (G15) the lead and its helpers are in engine2, not engine (\(e2?.agents.map(\.name) ?? []))")
    check([session(editorSession)?.pid, session(motionSession)?.pid] == pids, "GR13 (G15) …the same pids (nothing restarted)")
    let posts = (((try? JSONSerialization.jsonObject(with: h.run(["chat", "read", "engine2", "--last", "50", "--json"]).outData)) as? [[String: Any]]) ?? [])
        .filter { ($0["content"] as? String)?.contains("moved from engine to engine2") == true }.count
    check(posts == 1, "GR13 (G16) …said once in engine2's room, nothing done twice (\(posts))")
    check(roomsOf("isoeditor").contains("engine2") && roomsOf("gm").contains("engine2"), "GR13 (G15) …isoeditor invited to #engine2; gm's seat there")
    check(h.run(["group", "show", "studio"]).out.contains("engine2: watched by isodiag (its manager)"), "GR13 engine2 is a member, watched by isodiag")

    // GR10
    h.run(["daemon", "stop"], timeout: 60)
    _ = h.waitFor(20) { !h.hostRunning }
    r = h.run(["group", "ls"], timeout: 60)
    check(r.code == 0 && r.out.contains("studio") && !h.hostRunning, "GR10 group ls with the daemon stopped: answered, none started (\(r.code))")
    r = h.run(["group", "show", "studio", "--json"], timeout: 60)
    check(r.code == 0 && !h.hostRunning, "GR10 group show with the daemon stopped: answered, none started (\(r.code))")

    // GR11
    r = h.run(["group", "rm", "studio", "--release-members"], timeout: 90)
    check(r.code != 0 && r.err.contains("still owns"), "GR11 rm while it owns a service and a schedule: refused (\(r.code) \(r.err.prefix(200)))")
    h.run(["service", "rm", "web"], timeout: 60)
    h.run(["schedule", "rm", "tick"], timeout: 60)
    let engineBefore = sha("engine")
    r = h.run(["group", "rm", "studio", "--release-members"], timeout: 90)
    check(r.code == 0 && r.out.contains("its members are untouched"), "GR11 rm --release-members (\(r.code) \(r.err.prefix(200)))")
    check(sha("engine") == engineBefore && h.run(["group", "ls"]).out.contains("no groups yet"), "GR11 …engine untouched, no group left")
}
