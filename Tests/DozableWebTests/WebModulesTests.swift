import Foundation
import JavaScriptCore
import XCTest
import DozableHost
@testable import DozableWeb

/// 607 — the page script as native ES modules (`WebSource/app.js` + `WebSource/app/<layer>/*.js`): what ships
/// (every module hashed, served immutable, imported by its hashed RELATIVE name, the graph layered and closed),
/// and what the asset compiler refuses (a cycle, an import up a layer, a bare/absolute/missing specifier, a
/// dynamic import(), an orphan, an unprovided upcall, innerHTML in a module).
final class WebModulesTests: XCTestCase {
    static var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    static let layers = ["dom": 0, "core": 1, "components": 2, "views": 3]

    /// The specifiers a served page script imports (static imports only — the compiler allows nothing else).
    static func specifiers(_ text: String) -> [String] {
        let re = try! NSRegularExpression(pattern: #"(?m)^[ \t]*(?:import|export)\b[^'";=()]*?\bfrom[ \t]*'([^'\n]*)'|^[ \t]*import[ \t]*'([^'\n]*)'"#)
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            ns.substring(with: m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2))
        }
    }

    /// A specifier resolved like a browser does, against the importing script's public path.
    static func resolve(_ spec: String, against path: String) -> String {
        URL(string: spec, relativeTo: URL(string: "http://127.0.0.1:1" + path)!)!.path
    }

    /// Who may call the server directly: `fetch` only in these modules (core/api.js is THE request; the others fetch static
    /// files of this origin — the sprite, the engine, the offline check), and a live stream (`EventSource`) only in these
    /// three. Chat's modules go through core/chat-api.js (→ apiFetch) and core/chat-stream.js only.
    /// A workspace's lifecycle: its modules ship; core/ws-lifecycle.js is pure (no import) — the primary verb a state offers,
    /// how each verb is confirmed (the daemon's `WorkspaceVerb.confirm`), the plan route's and the action's bodies, when its
    /// button may be pressed; one component sends the eight actions, carrying the plan's sha, and asks the plan route first.
    func testTheLifecycleDialogs() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        for m in ["components/ws-lifecycle", "core/ws-lifecycle"] {
            XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served")
        }
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        let pure = try read("app/core/ws-lifecycle.js")
        XCTAssertTrue(Self.specifiers(pure).isEmpty, "core/ws-lifecycle.js is pure: it imports nothing")
        ctx.evaluateScript(pure.replacingOccurrences(of: "export ", with: ""))
        XCTAssertNil(thrown, thrown ?? "")
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("['setting-up','idle','working','waiting-on-you','starting','asleep','finished','archived'].map(primaryVerb)"),
                       #"["start","sleep","sleep","sleep","sleep","wake","reopen","restore"]"#)
        for v in WorkspaceVerb.allCases {
            XCTAssertEqual(js("confirmKind('\(v.rawValue)')"), "\"" + v.confirm.rawValue + "\"", "\(v.rawValue): confirmed as the daemon says")
        }
        XCTAssertEqual(js("planBody('w','sleep',{removeSandboxes:true, binFolders:true})"), #"{"workspace":"w","verb":"sleep"}"#, "flags only where they belong")
        XCTAssertEqual(js("planBody('w','delete',{removeSandboxes:true, binFolders:true})"), #"{"workspace":"w","verb":"delete","removeSandboxes":true,"binFolders":true}"#)
        let plan = "{workspace:'w', verb:'archive', sha:'0123456789abcdef', refusals:[], confirm:'typed', confirmName:'w'}"
        XCTAssertEqual(js("actionBody(" + plan + ", {removeSandboxes:true, typed:'w', binFolders:true})"),
                       #"{"action":"workspace-archive","workspace":"w","ifPlan":"0123456789abcdef","removeSandboxes":true,"confirm":"w"}"#)
        XCTAssertEqual(js("[canConfirm(" + plan + ", {typed:'w'}), canConfirm(" + plan + ", {typed:'x'}), canConfirm(" + plan + ", {})]"), "[true,false,false]",
                       "the name typed exactly")
        XCTAssertEqual(js("canConfirm({refusals:['no'], confirm:'none'}, {})"), "false", "never while it would be refused")
        XCTAssertEqual(js("[canConfirm({refusals:[], confirm:'none'}, {needsActsAsYou:true}), canConfirm({refusals:[], confirm:'none'}, {needsActsAsYou:true, actsAsYou:true})]"),
                       "[false,true]", "an unfenced manager's wake: the tick")
        // Who a wake starts acting as you: the manager when it runs unfenced, and any other agent it starts unfenced (Admin's).
        let rows = "{rows:[{name:'boss', isolation:'fenced', changes:true}, {name:'w-admin', isolation:'unfenced', changes:true}, {name:'idle', isolation:'unfenced', changes:false}]}"
        XCTAssertEqual(js("wakesActingAsYou('wake', " + rows + ", {name:'boss', actsAsYou:false})"), #"["w-admin"]"#, "an unfenced worker's wake: the tick")
        XCTAssertEqual(js("wakesActingAsYou('wake', " + rows + ", {name:'boss', actsAsYou:true})"), #"["boss","w-admin"]"#)
        XCTAssertEqual(js("wakesActingAsYou('sleep', " + rows + ", null)"), "[]", "only a wake starts anything")
        XCTAssertEqual(js("[sizeWords(6200000000), sizeWords(420000000), sizeWords(0)]"), #"["6.2 GB","420 MB",""]"#)
        // One component sends them, each its plan's sha; the plan route first; no other module sends a lifecycle action.
        let comp = try read("app/components/ws-lifecycle.js")
        XCTAssertTrue(comp.contains("api('workspace-lifecycle-plan'"), "the plan route")
        XCTAssertTrue(comp.contains("actOrThrow(actionBody(plan, o))"), "the action is the plan's")
        XCTAssertTrue(pure.contains("ifPlan: plan.sha"))
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        let verbs = try NSRegularExpression(pattern: #"action: '(workspace-(stop|sleep|wake|finish|reopen|archive|restore|delete))'"#)
        for f in files {
            let t = try read(f)
            XCTAssertEqual(verbs.numberOfMatches(in: t, range: NSRange(t.startIndex..., in: t)), 0, "\(f) sends a lifecycle action by hand")
        }
        for f in ["app/views/workspace.js", "app/views/home.js"] { XCTAssertTrue(try read(f).contains("ws-lifecycle.js"), "\(f) uses the dialogs") }
    }

    /// The wide views: their addresses (three tabs, an agent's Can do), the pure merge of the log and this dashboard's
    /// operations, the tabs enabled, the later rows drawn, and the one module that sends `mac-net-policy`.
    func testTheWorkspaceWideViews() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        for m in ["components/can-do", "core/ws-activity", "views/ws-network", "views/ws-folders", "views/ws-activity"] {
            XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served")
        }
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        let routes = try read("app/core/routes.js"), act = try read("app/core/ws-activity.js")
        XCTAssertTrue(Self.specifiers(act).isEmpty, "core/ws-activity.js is pure: it imports nothing")
        ctx.evaluateScript(routes.replacingOccurrences(of: "export ", with: ""))
        ctx.evaluateScript(act.replacingOccurrences(of: "export ", with: ""))
        XCTAssertNil(thrown, thrown ?? "")
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        for t in ["network", "folders", "activity"] {
            XCTAssertEqual(js("[parse('#/w/demo/\(t)').view, parse('#/w/demo/\(t)').tab]"), "[\"workspace\",\"\(t)\"]")
            XCTAssertEqual(js("canonical('#/w/demo/\(t)')"), "\"#/w/demo/\(t)\"")
        }
        XCTAssertEqual(js("[networkHash('d'), foldersHash('d'), activityHash('d'), canDoHash('d','mira')]"),
                       ##"["#/w/d/network","#/w/d/folders","#/w/d/activity","#/w/d/agent/mira/can-do"]"##)
        XCTAssertEqual(js("[parse('#/w/demo/agent/mira/can-do').view, parse('#/w/demo/agent/mira/can-do').agent]"), #"["wsagent","mira"]"#)
        XCTAssertEqual(js("parse('#/w/demo/permissions')"), "null", "Permissions has no address yet")
        // The merge: the log's lines and the ring's operations for this workspace's places, newest first, filtered.
        let lines = "[{at:'2026-11-20T10:00:00Z',by:'you',action:'created',text:'created'},{at:'2026-11-20T10:05:00Z',by:'doz',action:'worker-added',agent:'bot1',text:'added the worker bot1'}]"
        let ops = "[{id:'1',action:'net-policy',label:'net-policy wsa',sandbox:'wsa',state:'done',text:'ok',startedAt:'2026-11-20T10:03:00Z'}," +
            "{id:'2',action:'sleep',label:'sleep other',sandbox:'other',state:'done',text:'',startedAt:'2026-11-20T10:04:00Z'}," +
            "{id:'3',action:'mac-net-policy',label:'allow x.example for session wsu on this Mac',state:'done',text:'',startedAt:'2026-11-20T10:06:00Z'}," +
            "{id:'4',action:'workspace-sleep',label:'sleep demo',state:'done',text:'',startedAt:'2026-11-20T10:07:00Z'}]"
        let places = "['wsa','@mac/wsu']"
        XCTAssertEqual(js("mergeActivity(\(lines), \(ops), 'demo', \(places), 'all').map(x => x.kind + ':' + (x.id || x.action))"),
                       #"["op:4","op:3","log:worker-added","op:1","log:created"]"#, "another sandbox's operation is not this workspace's")
        XCTAssertEqual(js("mergeActivity(\(lines), \(ops), 'demo', \(places), 'network').map(x => x.id)"), #"["3","1"]"#)
        XCTAssertEqual(js("mergeActivity(\(lines), \(ops), 'demo', \(places), 'agents').map(x => x.action)"), #"["worker-added"]"#)
        XCTAssertEqual(js("mergeActivity(\(lines), \(ops), 'demo', \(places), 'lifecycle').map(x => x.action)"), #"["workspace-sleep","created"]"#)
        XCTAssertEqual(js("mergeActivity(\(lines), \(ops), 'demo', \(places), 'you').length"), "4")
        // The tabs are enabled; Permissions still coming, saying where its answer is today.
        let ws = try read("app/views/workspace.js")
        for t in ["network", "folders", "activity"] { XCTAssertTrue(ws.contains("{ id: '\(t)', label:") && ws.contains("href: (w) => \(t)Hash(w)"), t) }
        XCTAssertTrue(ws.contains("today: each agent’s Can do"))
        let cando = try read("app/components/can-do.js")
        XCTAssertFalse(cando.contains("LATER_ROWS") || cando.contains("'aria-disabled'") || cando.contains("'later'"),
                       "the permissions and ceiling rows are data now (workspace-reach), drawn like every other row")
        // mac-net-policy is sent by Network & secrets only; the reads are POSTs to their own routes.
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        for f in files where f != "app/views/ws-network.js" { XCTAssertFalse(try read(f).contains("'mac-net-policy'"), "\(f) sends mac-net-policy") }
        XCTAssertTrue(try read("app/views/ws-network.js").contains("api('workspace-reach', { method: 'POST'"))
        XCTAssertTrue(try read("app/views/ws-folders.js").contains("api('workspace-folders', { method: 'POST'"))
        XCTAssertTrue(try read("app/views/ws-activity.js").contains("api('workspace-activity', { method: 'POST'"))
    }

    /// The Runs tab: served, its address, its three reads as POSTs to their own routes, the room actions only from it (never
    /// `loose`), rm's name typed, and a closed room's composer off with its notice; the Finish dialog's "without an archive".
    func testTheRunsTabAndTheRoomActions() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/views/ws-runs-") }, "views/ws-runs is served")
        let ctx = try XCTUnwrap(JSContext())
        ctx.evaluateScript(try read("app/core/routes.js").replacingOccurrences(of: "export ", with: ""))
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("[parse('#/w/demo/runs').view, parse('#/w/demo/runs').tab, runsHash('demo')]"), ##"["workspace","runs","#/w/demo/runs"]"##)
        let runs = try read("app/views/ws-runs.js")
        for route in ["workspace-runs", "workspace-run-chat", "chat-room-plan"] { XCTAssertTrue(runs.contains("api('\(route)', { method: 'POST'"), route) }
        XCTAssertFalse(runs.contains("loose"), "never a loose room from a browser")
        XCTAssertTrue(runs.contains("typed === room") && runs.contains("b.confirm = typed"), "rm only with the name typed")
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        for f in files where f != "app/views/ws-runs.js" {
            let t = try read(f)
            for action in ["'chat-room-archive'", "'chat-room-rm'", "'workspace-run-archive'"] { XCTAssertFalse(t.contains(action), "\(f) sends \(action)") }
        }
        let rooms = try read("app/views/chat-rooms.js")
        XCTAssertTrue(rooms.contains("state.chat.srv.closed") && rooms.contains("Reopen it to post"), "a closed room's composer says why it is off")
        XCTAssertTrue(try read("app/components/ws-lifecycle.js").contains("Finish without an archive"))
        XCTAssertTrue(try read("app/core/ws-lifecycle.js").contains("b.noArchive = true"))
    }

    /// Chat on: one component (`components/chat-on.js`) sends `chat-on`, and every place that says chat is off uses it (the
    /// Chat page and a workspace's Room tab, the set-up item, the wizard's room and gap); only a workspace's page sends
    /// `workspace-make-room`.
    func testChatOnIsOneComponent() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        XCTAssertTrue(try WebAssets.load().assets.keys.contains { $0.hasPrefix("/assets/app/components/chat-on-") })
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        var on: [String] = [], room: [String] = []
        for f in files {
            let t = try read(f)
            if t.contains("'chat-on'") { on.append(f) }
            if t.contains("'workspace-make-room'") { room.append(f) }
        }
        XCTAssertEqual(on, ["app/components/chat-on.js"])
        XCTAssertEqual(room, ["app/views/workspace.js"])
        XCTAssertTrue(try read("app/views/chat.js").contains("chatOnForm("))
        XCTAssertTrue(try read("app/components/ws-gaps.js").contains("chatOnInline("))
        XCTAssertTrue(try read("app/views/wsn-custom.js").contains("chatOnForm({ onOn: async () => { w.chatStarting = true; await chatNavCheck(); changed(true); chatComing(w); } })"), "the wizard's How they chat")
        XCTAssertTrue(try read("app/views/ws-home.js").contains("gapsList(gaps, { onChatOn: cur.o.onChatOn })"), "Home's setting-up checklist")
        XCTAssertTrue(try read("app/views/workspace.js").contains("onChatOn: chatCameOn"))
    }

    /// Asks: the card and the one answer path ship; only core/asks.js sends `chat-decide` (the card and the space diagram
    /// both call it); the card is drawn by chat-messages for an ask, and chat-live redraws it on the stream's `ask` event.
    func testTheAskCardAndItsOneAnswerPath() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        for m in ["core/asks", "components/chat-ask"] {
            XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served")
        }
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        var senders: [String] = []
        for f in files where try read(f).contains("'chat-decide'") { senders.append(f) }
        XCTAssertEqual(senders, ["app/core/asks.js"], "only core/asks.js sends chat-decide")
        let asks = try read("app/core/asks.js")
        for fn in ["export async function answerAsk", "export async function answerFromDiagram", "export function rememberAttention",
                   "export function onAskChange", "export function canAnswer"] { XCTAssertTrue(asks.contains(fn), fn) }
        XCTAssertTrue(asks.contains("if (isRemote()) return { refused: MAC_ONLY }"), "another computer: no request")
        let card = try read("app/components/chat-ask.js")
        XCTAssertTrue(card.contains("answerAsk("))
        // Its rows keep the native controls (out of sight, never removed): the keyboard and assistive technology are the
        // browser's own.
        XCTAssertTrue(card.contains("type: q.multi ? 'checkbox' : 'radio'"), "the card's rows are native radios and checkboxes")
        // The panes' drawers are chat's own: in the chat window's closure (its entry reaches them).
        let chatEntry = try XCTUnwrap(a.assets.keys.first { $0.hasPrefix("/assets/chat-") && $0.hasSuffix(".js") })
        var reached = Set<String>(), queue = [chatEntry]
        while let p = queue.popLast() {
            for spec in Self.specifiers(String(decoding: try XCTUnwrap(a.assets[p], p).data, as: UTF8.self)) {
                let t = Self.resolve(spec, against: p)
                if reached.insert(t).inserted { queue.append(t) }
            }
        }
        XCTAssertTrue(reached.contains { $0.hasPrefix("/assets/app/components/chat-drawers-") }, "components/chat-drawers.js is in the chat window's closure")
        // Chat's modules build their markup as nodes, never from a string.
        for f in files where f.split(separator: "/").last?.hasPrefix("chat") == true {
            XCTAssertFalse(try read(f).contains("innerHTML"), "\(f) sets no innerHTML")
        }
        XCTAssertTrue(try read("app/views/chat-messages.js").contains("askCard(m)"))
        let live = try read("app/views/chat-live.js")
        XCTAssertTrue(live.contains("e.kind === 'ask'") && live.contains("add(m, true)"))
    }

    func testFetchAndEventSourceOnlyWhereTheyAreAllowed() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        var fetchers: Set<String> = [], streams: Set<String> = []
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js", "chat.js"]
        for f in files {
            let text = try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8)
            if text.contains("fetch(") && text.range(of: #"(?<![A-Za-z])fetch\("#, options: .regularExpression) != nil { fetchers.insert(f) }
            if text.contains("EventSource(") { streams.insert(f) }
        }
        XCTAssertEqual(fetchers, ["app/core/api.js", "app/core/reconnect.js", "app/components/terminal.js", "app/dom/icons.js"])
        // 745: the chat window's ear for its own operations (core/op-stream.js) — the dashboard's stream, only while one runs.
        XCTAssertEqual(streams, ["app/core/events.js", "app/core/chat-stream.js", "app/core/op-stream.js", "app/views/sandbox-files.js"])
        for f in files where f.contains("/chat") {
            let text = try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8)
            for never in ["innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "X-Doz-CSRF", "localStorage.setItem('sb", "/api/v1/chat/stream'", "eval("] where !(never == "/api/v1/chat/stream'" && f == "app/core/chat-stream.js") {
                XCTAssertFalse(text.contains(never), "\(f): \(never)")
            }
        }
    }

    /// A workspace's page: its modules ship; the permissions tab's name is ONE constant; `core/ws-log.js` is pure (no
    /// import) with its `interleave`; and there is ONE chat client — only views/chat.js makes the composer (`chat-text`), only
    /// core/chat-stream.js opens chat's stream, and the workspace's modules neither fetch nor stream (they MOVE the Chat
    /// page's surface with `mountChat`).
    func testTheWorkspacePageIsOneChatClient() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        for m in ["views/workspace", "views/ws-home", "components/ws-card", "components/ws-brief", "components/ws-panel", "core/ws-log"] {
            XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served")
        }
        let ws = try read("app/views/workspace.js")
        XCTAssertTrue(ws.contains("export const PERMISSIONS_TAB = 'Permissions';"))
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        var named: [String] = [], composers: [String] = []
        for f in files {
            let text = try read(f)
            if text.contains("'Permissions'") { named.append(f) }
            if text.contains("id: 'chat-text'") { composers.append(f) }
        }
        XCTAssertEqual(named, ["app/views/workspace.js"], "the tab's name is written once")
        XCTAssertEqual(ws.components(separatedBy: "'Permissions'").count, 2, "…exactly once")
        XCTAssertEqual(composers, ["app/views/chat.js"], "one composer")
        let log = try read("app/core/ws-log.js")
        XCTAssertTrue(Self.specifiers(log).isEmpty, "core/ws-log.js is pure: it imports nothing")
        XCTAssertTrue(log.contains("export function interleave("))
        // Home never opens chat's stream: its two reads are plain GETs (the room's last messages, the open asks).
        let home = try read("app/views/ws-home.js")
        XCTAssertTrue(home.contains("api('chat/asks')") && home.contains("'/messages?limit=2'"))
        for f in ["app/views/workspace.js", "app/views/ws-home.js", "app/components/ws-card.js", "app/components/ws-brief.js", "app/components/ws-panel.js", "app/core/ws-log.js"] {
            let text = try read(f)
            for never in ["fetch(", "EventSource(", "openChatStream", "chat/stream", "innerHTML", "chat-text"] {
                XCTAssertFalse(text.contains(never), "\(f): \(never)")
            }
        }
        XCTAssertTrue(ws.contains("mountChat("), "the page moves the Chat page's surface")
        // Every tab in the mockups' order; only Room works.
        let order = ["'Room'", "'Agents'", "PERMISSIONS_TAB", "'Network & secrets'", "'Folders & points'", "'Activity'", "'Settings'"]
        let at = order.map { ws.range(of: "label: " + $0)?.lowerBound }
        XCTAssertFalse(at.contains(nil), "every tab")
        XCTAssertEqual(at.compactMap { $0 }, at.compactMap { $0 }.sorted(), "in the mockups' order")
    }

    /// The Agents tab and an agent's screen: their modules ship; `core/routes.js` (pure — no import) parses #/w/W/agents and
    /// #/w/W/agent/A[/S|~home] (run here in JavaScriptCore) and `placeHash` keeps a framed address only for the frame's
    /// place; and no module writes a place's address (`#/sandbox/…`, `#/sessions/…` into the location) but through it.
    func testTheAgentsTabAndTheFramedAddresses() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        for m in ["views/ws-agents", "components/put-in-workspace", "components/agent-frame"] {
            XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served")
        }
        let routes = try read("app/core/routes.js")
        XCTAssertTrue(Self.specifiers(routes).isEmpty, "core/routes.js is pure: it imports nothing")
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        ctx.evaluateScript(routes.replacingOccurrences(of: "export ", with: ""))
        XCTAssertNil(thrown, thrown ?? "")
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        func parsed(_ hash: String) -> [String: Any]? {
            (try? JSONSerialization.jsonObject(with: Data(js("parse('\(hash)')").utf8))) as? [String: Any]
        }
        XCTAssertEqual(parsed("#/w/demo/agents")?["view"] as? String, "workspace")
        XCTAssertEqual(parsed("#/w/demo/agents")?["tab"] as? String, "agents")
        XCTAssertEqual(parsed("#/w/demo")?["tab"] as? String, "home", "a workspace opens on its Home")
        XCTAssertEqual(parsed("#/w/demo")?["room"] as? NSNull, NSNull())
        XCTAssertEqual(js("[parse('#/w/d/room').view, parse('#/w/d/room').tab, parse('#/w/d/room').room, parse('#/w/d/room/x').tab, parse('#/w/d/room/x').room]"),
                       #"["workspace","room",null,"room","x"]"#, "the Room tab: the main room, or another by its label")
        XCTAssertEqual(js("[canonical('#/w/d'), canonical('#/w/d/'), canonical('#/w/d/home'), canonical('#/w/d/room'), canonical('#/w/d/room/'), canonical('#/w/d/room/x')]"),
                       ##"["#/w/d","#/w/d","#/w/d","#/w/d/room","#/w/d/room","#/w/d/room/x"]"##)
        XCTAssertEqual(js("[roomHash('d'), roomHash('d','x'), workspaceHash('d'), workspaceHash('d','x')]"),
                       ##"["#/w/d/room","#/w/d/room/x","#/w/d","#/w/d/room/x"]"##, "workspaceHash is Home; with a label, that room")
        XCTAssertEqual(js("parse('#/w/d/home')"), "null", "Home has one address")
        // The Workspaces page: its address, served, and drawn from the listing alone (no workspace's own read, no message).
        XCTAssertEqual(js("[parse('#/workspaces').view, hashFor('workspaces'), canonical('#/workspaces')]"), ##"["workspaces","#/workspaces","#/workspaces"]"##)
        // 791r: the agents you keep are #/agents…; #/bots… (every earlier link) leads there, tab and all.
        XCTAssertEqual(js("[parse('#/agents').view, parse('#/agents/~new').param, parse('#/agents/mira').param, parse('#/agents/mira/runs').tab, hashFor('bots'), botHash('mira'), botHash('mira', 'roles')]"),
                       ##"["bots","~new","mira","runs","#/agents","#/agents/mira","#/agents/mira/roles"]"##)
        XCTAssertEqual(js("[canonical('#/bots'), canonical('#/bots/~new'), canonical('#/bots/mira'), canonical('#/bots/mira/identity'), canonical('#/agents/mira')]"),
                       ##"["#/agents","#/agents/~new","#/agents/mira","#/agents/mira/identity","#/agents/mira"]"##)
        XCTAssertEqual(js("[parse('#/bots'), parse('#/bots/mira')]"), "[null,null]", "the old addresses are only redirects")
        XCTAssertEqual(js("parse('#/w/d/agents').view"), "\"workspace\"", "a workspace's Agents tab is not the roster")
        for m in ["views/workspaces", "components/ws-next"] { XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served") }
        let wsl = try read("app/views/workspaces.js")
        XCTAssertTrue(wsl.contains("loadWorkspaces(0)") && !wsl.contains("loadWorkspace(") && !wsl.contains("api("), "one listing read")
        XCTAssertTrue(wsl.contains("'doz.workspaces.layout'") && wsl.contains("'doz.workspaces.sort'"))
        XCTAssertTrue(try read("index.html").contains(##"<a class="ng-label" href="#/workspaces" data-nav="workspaces""##), "the sidebar's heading leads there")
        for (hash, session) in [("#/w/demo/agent/gamma", nil), ("#/w/demo/agent/gamma/~home", "~home"), ("#/w/demo/agent/bot_1.a/claude-2", "claude-2")] as [(String, String?)] {
            let p = parsed(hash)
            XCTAssertEqual(p?["view"] as? String, "wsagent", hash)
            XCTAssertEqual(p?["param"] as? String, "demo", hash)
            XCTAssertEqual(p?["agent"] as? String, hash.split(separator: "/")[4].description, hash)
            XCTAssertEqual(p?["session"] as? String, session, hash)
        }
        XCTAssertEqual(js("parse('#/w/demo/agent/gamma/can-do').tab"), #""can-do""#, "Can do: an address of its own")
        XCTAssertEqual(js("canonical('#/w/demo/agent/gamma/can-do')"), "\"#/w/demo/agent/gamma/can-do\"")
        for bad in ["#/w/demo/agent/", "#/w/demo/agent/-x", "#/w/demo/agent/.x", "#/w/Demo/agents", "#/w/demo/agent/a/b/c"] {
            XCTAssertEqual(js("parse('\(bad)')"), "null", bad)
        }
        let frame = "{workspace:'demo',agent:'gamma',kind:'sandbox',place:'gamma'}"
        XCTAssertEqual(js("placeHash('sandbox','gamma','claude-2',\(frame))"), "\"#/w/demo/agent/gamma/claude-2\"", "a session tab keeps the frame")
        XCTAssertEqual(js("placeHash('sandbox','gamma','~home',\(frame))"), "\"#/w/demo/agent/gamma/~home\"")
        XCTAssertEqual(js("placeHash('sandbox','gamma',null,\(frame))"), "\"#/w/demo/agent/gamma\"")
        XCTAssertEqual(js("placeHash('sandbox','other','claude',\(frame))"), "\"#/sandbox/other/claude\"", "another place leaves it")
        XCTAssertEqual(js("placeHash('mac','gamma',null,\(frame))"), "\"#/sessions/mac/gamma\"", "another kind leaves it")
        XCTAssertEqual(js("placeHash('sandbox','gamma',null,null)"), "\"#/sandbox/gamma\"")
        XCTAssertEqual(js("placeHash('mac','wsu',null,{workspace:'d',agent:'wsu',kind:'mac',place:'wsu'})"), "\"#/w/d/agent/wsu\"")
        XCTAssertEqual(js("placeHash('mac','wsu',null,null)"), "\"#/sessions/mac/wsu\"")
        // 902: one Sessions page for every session — its pane's addresses, and every older address of the Mac's sessions.
        XCTAssertEqual(js("[parse('#/sessions').view, parse('#/sessions/mac/build').param, parse('#/sessions/mac/build').session, parse('#/sessions/sb-1/shell').param, parse('#/sessions/sb-1/shell').session]"),
                       ##"["sessions","@mac","build","sb-1","shell"]"##)
        XCTAssertEqual(js("[sessionsHash('@mac','build'), sessionsHash('sb-1','shell'), sessionsHash(null,null), hashFor('sessions'), hashFor('mac')]"),
                       ##"["#/sessions/mac/build","#/sessions/sb-1/shell","#/sessions","#/sessions","#/sessions"]"##)
        XCTAssertEqual(js("[canonical('#/mac/here'), canonical('#/mac/here/'), canonical('#/mac/here/build'), canonical('#/mac/sessions'), canonical('#/terminals'), canonical('#/sessions'), canonical('#/mac/build'), canonical('#/mac/sandboxes')]"),
                       ##"["#/sessions","#/sessions","#/sessions/mac/build","#/sessions","#/sessions","#/sessions","#/sessions/mac/build","#/mac/sandboxes"]"##)
        XCTAssertEqual(js("[parse('#/mac/here'), parse('#/mac/here/build'), parse('#/mac/sessions'), parse('#/sessions/Bad/x'), parse('#/sessions/mac/')]"), "[null,null,null,null,null]",
                       "the old addresses are only redirects")
        // No module writes a place's address into the location but through placeHash (links — href — stay plain).
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        let writer = try NSRegularExpression(pattern: #"(location\.hash\s*=|replaceState\()[^;\n]*'#/(sandbox|mac/here|sessions)/"#)
        for f in files where f != "app/core/routes.js" {
            let text = try read(f)
            XCTAssertEqual(writer.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)), 0, "\(f) writes a place's address itself")
        }
        // The tab row: Room and Agents work; the permissions tab's name is still the one constant.
        let ws = try read("app/views/workspace.js")
        XCTAssertTrue(ws.contains("{ id: 'agents', label: 'Agents', href:"), "Agents is enabled")
        // Filing: only the three typed actions, never another workspace-* one.
        let piw = try read("app/components/put-in-workspace.js")
        let sent = Set(try NSRegularExpression(pattern: #"action: '(workspace-[a-z]+)'"#).matches(in: piw, range: NSRange(piw.startIndex..., in: piw))
            .map { (piw as NSString).substring(with: $0.range(at: 1)) })
        XCTAssertEqual(sent, ["workspace-adopt", "workspace-new", "workspace-release"])
    }

    /// The New workspace wizard (782): its modules ship; `#/new-workspace[?bot=NAME|?template=ID]` is a modal address;
    /// `core/ws-new.js` is pure and its steps, name rule, requests and drawing do what the wizard relies on (in
    /// JavaScriptCore); what it sends is exactly `workspace-new`, `workspace-start`, `workspace-from-template` and (the
    /// inline bot, at Create) `bot-new`; only the wizard and a workspace's page start one; nothing leaves the wizard; no
    /// "micro VM" in its words.
    func testTheNewWorkspaceWizard() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        for m in ["views/new-workspace", "views/wsn-custom", "views/wsn-state", "components/wsn-picture", "core/ws-new"] {
            XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served")
        }
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        ctx.evaluateScript(try read("app/core/routes.js").replacingOccurrences(of: "export ", with: ""))
        let pure = try read("app/core/ws-new.js")
        XCTAssertTrue(Self.specifiers(pure).isEmpty, "core/ws-new.js is pure: it imports nothing")
        ctx.evaluateScript(pure.replacingOccurrences(of: "export ", with: ""))
        XCTAssertNil(thrown, thrown ?? "")
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("parse('#/new-workspace').modal"), "true")
        XCTAssertEqual(js("parse('#/new-workspace?bot=mira').param"), "\"mira\"")
        XCTAssertEqual(js("parse('#/new-workspace?template=fix-it').template"), "\"fix-it\"")
        XCTAssertEqual(js("MODAL_VIEWS.has('new-workspace')"), "true")
        XCTAssertEqual(js("WSN_STEPS.map((s) => s.title)"), #"["Name","Manager","Workers","How they chat","Confirm"]"#)
        XCTAssertEqual(js("[nameProblem('', []), nameProblem('Bad', []), nameProblem('w3', ['w3']), nameProblem('w4', ['w3'])]"),
                       #"["Give it a name","1–40 characters of a-z, 0-9 and -, not starting with -","w3 is taken",null]"#)
        XCTAssertEqual(js("[nextFree('boss', []), nextFree('boss', ['boss1', 'boss2'])]"), #"["boss1","boss3"]"#)
        XCTAssertEqual(js("[descriptionText(''), descriptionText('  '), descriptionText('a'), descriptionText('a\\n')]"), #"["","","a\n","a\n"]"#)
        // Custom's request: the defaults (a new empty folder, nothing else), a description, a manager where its bot runs,
        // the project's preset (fromProject, no network), a room under another name with invites, an existing room, none.
        XCTAssertEqual(js("requestFrom({name:'w', newFolder:true, network:'locked', workerIsolation:'fenced', room:{mode:'new',name:''}, invite:[]})"),
                       #"{"workspace":"w","newFolder":true,"network":"locked","workerIsolation":"fenced"}"#)
        XCTAssertEqual(js("requestFrom({name:'w', description:'Make it', folder:{path:'/x', mode:'ro'}, fromProject:true, network:'open', manager:'otto', managerIsolation:'unfenced', workerIsolation:'vm', room:{mode:'new',name:'team'}, invite:['vera']})"),
                       #"{"workspace":"w","brief":"Make it\n","folders":[{"path":"/x","mode":"ro"}],"fromProject":true,"manager":"otto","managerIsolation":"unfenced","workerIsolation":"vm","roomName":"team","invite":["vera"]}"#)
        XCTAssertEqual(js("requestFrom({name:'w', newFolder:true, room:{mode:'existing',name:'general'}})"), #"{"workspace":"w","newFolder":true,"room":"general"}"#)
        XCTAssertEqual(js("requestFrom({name:'w', newFolder:true, room:{mode:'none'}, invite:['x']})"), #"{"workspace":"w","newFolder":true,"noRoom":true}"#)
        XCTAssertEqual(js("templateRequestFrom({template:'solo', name:'w3', folder:null, manager:null, actsAsYou:false})"), #"{"template":"solo","workspace":"w3"}"#)
        // The drawing: the renderer's words — the version line first; the manager where its bot runs; new workers' place.
        let pic = js("pictureText({name:'w3', managerName:'mira', managerWhere:'vm', workerIsolation:'fenced', room:{mode:'new',name:'w3'}, invite:['vera']})")
        XCTAssertTrue(pic.hasPrefix("\"doz: space/3.1\\n"), pic)
        XCTAssertTrue(pic.contains("sandbox:box") && pic.contains("new-workers") && pic.contains("vera"), pic)
        XCTAssertEqual(js("templateAgentWords({name:'reviewer', role:'reviewer', where:'fenced', readOnly:true})"), #"["reviewer","reviewer — reads only","Fenced on this Mac"]"#)
        // The Admin template's agent runs unfenced: it says so, and its screen asks the tick.
        XCTAssertEqual(js("templateAgentWords({name:'admin', role:'worker', where:'unfenced'})"), #"["admin","worker","Unfenced — acts as you"]"#)
        XCTAssertEqual(js("[templateUnfenced({agents:[{name:'admin', where:'unfenced'}]}), templateUnfenced({agents:[{name:'agent', where:'fenced'}]}), templateUnfenced(null)]"),
                       #"[["admin"],[],[]]"#)
        XCTAssertEqual(js("templateRequestFrom({template:'admin', name:'w3', folder:null, manager:null, actsAsYou:true})"), #"{"template":"admin","workspace":"w3","actsAsYou":true}"#)
        let wizard = try read("app/views/new-workspace.js")
        XCTAssertTrue(wizard.contains("templateUnfenced((w.templates || []).find((x) => x.id === w.template))"), "a template's unfenced agents need the tick")
        XCTAssertTrue(wizard.contains("(actsAsYouNames(w).length > 0 && !w.actsAsYou)"), "Create waits for the tick")
        XCTAssertTrue(wizard.contains("tick.checked = !!w.actsAsYou") && wizard.contains("actsAsYou: false });\n  go('template'"), "never preselected")
        // What the pages send: the wizard's four actions; only the wizard and a workspace's page start one.
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        let action = try NSRegularExpression(pattern: #"action: '([a-z-]+)'"#)
        func sent(_ f: String) throws -> Set<String> {
            let t = try read(f)
            return Set(action.matches(in: t, range: NSRange(t.startIndex..., in: t)).map { (t as NSString).substring(with: $0.range(at: 1)) })
        }
        XCTAssertEqual(try sent("app/views/new-workspace.js"), ["workspace-new", "workspace-start", "workspace-from-template", "bot-new"])
        XCTAssertEqual(try sent("app/views/wsn-custom.js"), ["bot-set", "bot-token"], "a folded bot's one fix")
        for f in files where !["app/views/new-workspace.js", "app/views/workspace.js"].contains(f) {
            XCTAssertFalse(try sent(f).contains("workspace-start"), "\(f) starts a workspace")
            XCTAssertFalse(try sent(f).contains("workspace-from-template"), "\(f) makes a workspace from a template")
        }
        let wiz = try ["app/views/new-workspace.js", "app/views/wsn-custom.js", "app/views/wsn-state.js", "app/components/wsn-picture.js"].map(read).joined()
        XCTAssertTrue(wiz.contains("api('workspace-plan'"), "the plan route")
        XCTAssertTrue(wiz.contains("api('templates')"), "the templates route")
        XCTAssertTrue(wiz.contains("new AbortController()"), "the latest plan wins")
        XCTAssertFalse(wiz.contains("location.replace('#/agents") || wiz.contains("'#/agents/~new'") || wiz.contains("'#/bots"), "nothing leaves the wizard")
        XCTAssertFalse(wiz.lowercased().contains("micro vm"), "Sandbox, never micro VM")
        XCTAssertFalse(wiz.contains("'Brief'") || wiz.contains("References"), "description, never brief")
        XCTAssertTrue(wiz.contains("loadRenderer()"), "drawn with the dashboard's own renderer")
        XCTAssertTrue(try read("app/components/bot-form.js").contains("field('Agent name'"), "the owner's label, in 791r's word")
    }

    /// A made workspace whose agent already waits on you (it exited in error) is never said "started".
    func testAMadeWorkspaceThatWaitsOnYouIsNotSaidStarted() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        ctx.evaluateScript(try read("app/core/ws-new.js").replacingOccurrences(of: "export ", with: ""))
        XCTAssertNil(thrown, thrown ?? "")
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("madeNote('w2', 'w2 is made and started', 'ok', {state: 'waiting-on-you'})"),
                       #"["w2 is made but waits on you — its room says why","warn"]"#)
        XCTAssertEqual(js("madeNote('w2', 'w2 is made and started', 'ok', {state: 'idle'})"), #"["w2 is made and started","ok"]"#)
        XCTAssertEqual(js("madeNote('w2', 'w2 is made and started', 'ok', undefined)"), #"["w2 is made and started","ok"]"#)
        XCTAssertTrue(try read("app/views/new-workspace.js").contains("[line, tone] = madeNote(name, line, tone,"), "every made workspace's note")
    }

    /// The "Discard this new workspace?" question goes with its wizard: closed or replaced any other way (the browser's Back,
    /// a new address), it never floats over the next page or wizard, and a late Discard acts on no other wizard.
    func testTheDiscardQuestionGoesWithItsWizard() throws {
        let modal = try String(contentsOf: Self.root.appendingPathComponent("Sources/DozableWeb/WebSource/app/components/modal.js"), encoding: .utf8)
        XCTAssertTrue(modal.contains("export function closeWizardModal() {\n  dropCloseAsk();"), "closing the wizard takes its question")
        XCTAssertTrue(modal.contains("if (was !== v) dropCloseAsk();"), "another wizard takes it too")
        XCTAssertTrue(modal.contains("if (state.modal !== asked) return;"), "a late Discard acts on no other wizard")
        XCTAssertTrue(modal.contains("closeAsk = dialog("), "the question is kept to be taken")
    }

    /// Add a worker's comparison table scrolls sideways in its own box: its heads never stick there (the page's sticky offset
    /// pushed them down over the first rows).
    func testAddAWorkersTableHeadsDoNotStickInTheirBox() throws {
        let css = try String(contentsOf: Self.root.appendingPathComponent("Sources/DozableWeb/WebSource/app.css"), encoding: .utf8)
        let rule = try XCTUnwrap(css.range(of: ".aw-cmp thead th { position: relative; top: auto; }"), "the table's heads do not stick")
        let sticky = try XCTUnwrap(css.range(of: "#view thead th { position: sticky;"))
        XCTAssertGreaterThan(rule.lowerBound, sticky.lowerBound, "in the later layer (views), after the page's sticky heads")
    }

    /// A recipe's tags read as words ("Dozable unpublished"), never run together.
    func testARecipesTagsReadAsWords() throws {
        let settings = try String(contentsOf: Self.root.appendingPathComponent("Sources/DozableWeb/WebSource/app/views/settings.js"), encoding: .utf8)
        let ctx = try XCTUnwrap(JSContext())
        let fn = try XCTUnwrap(settings.components(separatedBy: "\n").first { $0.hasPrefix("function spacedTags(") })
        ctx.evaluateScript(fn)
        XCTAssertEqual(ctx.evaluateScript("JSON.stringify(spacedTags(['Dozable', null, 'unpublished']).join(''))")?.toString(), "\"Dozable unpublished\"")
        XCTAssertTrue(settings.contains("' ', spacedTags(tags))"), "a recipe row's tags")
        XCTAssertTrue(settings.contains("h('div', { class: 'recipe-facts' }, spacedTags(["), "a recipe page's tags")
    }

    /// Leaving a modal for an address: the page under it is kept as it was ONLY when the history entry is that page's own
    /// (the browser's Back, the modal's close) — every routed page stamps its entry (`history.state.dozPage`) and in-page
    /// address changes keep the stamp; an address that replaced the modal's entry routes the page again, even when it equals
    /// the page's (a second "new bot" trip once showed a stale editor). Every entry opens a fresh New workspace wizard.
    func testTheRouterRoutesAPageAgainWhenTheModalsEntryWasReplaced() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let router = try read("app/core/router.js")
        XCTAssertTrue(router.contains("if (location.hash === state.bgHash && pageEntry()) return;"))
        XCTAssertTrue(router.contains("history.replaceState({ dozPage: state.bgStamp }, '')"))
        XCTAssertEqual(router.components(separatedBy: "stampPage();").count - 1, 2, "a page and an agent's page each stamp their entry")
        for f in ["app/views/sandbox-terminals.js", "app/views/mac.js", "app/views/sandbox.js"] {
            XCTAssertFalse(try read(f).contains("history.replaceState(null"), "\(f) keeps the page's stamp")
        }
        let wiz = try read("app/views/new-workspace.js")
        XCTAssertTrue(wiz.contains("export function openNewWorkspace(bot) {\n  forgetNewWorkspace();"), "every entry is fresh")
        XCTAssertTrue(try read("app.js").contains("openNewWorkspace();"))
        XCTAssertTrue(try read("app/views/home.js").contains("openNewWorkspace()"))
        XCTAssertFalse(try read("app/views/bot.js").contains("botReturn"), "no round trip through the bot editor")
        let ctx = try XCTUnwrap(JSContext())
        ctx.evaluateScript(try read("app/core/routes.js").replacingOccurrences(of: "export ", with: ""))
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("parse('#/new-workspace?template=fix-it').template"), "\"fix-it\"")
        XCTAssertEqual(js("parse('#/new-workspace?template=fix-it').modal"), "true")
        XCTAssertEqual(js("parse('#/new-workspace?template=Fix')"), "null")
        XCTAssertEqual(js("parse('#/new-workspace').template"), "null")
    }

    /// The isolation guide: its modules served; both addresses parse (and nothing else under #/guide/); core/isolation.js is
    /// pure, lists the four choices in order of isolation, and its control words are exactly `doz worker ls`'s
    /// (WorkerLaunch.control); every view that draws an isolation chip draws it through components/iso-chip.js, which links
    /// to the guide at that choice.
    func testTheIsolationGuide() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        for m in ["views/isolation-guide", "core/isolation", "components/iso-chip"] {
            XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served")
        }
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        ctx.evaluateScript(try read("app/core/routes.js").replacingOccurrences(of: "export ", with: ""))
        let pure = try read("app/core/isolation.js")
        XCTAssertTrue(Self.specifiers(pure).isEmpty, "core/isolation.js is pure: it imports nothing")
        ctx.evaluateScript(pure.replacingOccurrences(of: "export ", with: ""))
        XCTAssertNil(thrown, thrown ?? "")
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("[parse('#/guide/isolation').view, parse('#/guide/isolation').param]"), #"["guide",null]"#)
        for id in ["vm", "fenced", "unfenced", "elsewhere"] {
            XCTAssertEqual(js("parse('#/guide/isolation/\(id)').param"), "\"\(id)\"")
            XCTAssertEqual(js("guideHash('\(id)')"), "\"#/guide/isolation/\(id)\"")
            XCTAssertEqual(js("canonical('#/guide/isolation/\(id)')"), "\"#/guide/isolation/\(id)\"")
        }
        XCTAssertEqual(js("parse('#/guide/isolation/cloud')"), "null")
        XCTAssertEqual(js("parse('#/guide')"), "null")
        XCTAssertEqual(js("ISOLATIONS.map((x) => x.id)"), #"["vm","fenced","unfenced","elsewhere"]"#, "in order of isolation")
        XCTAssertEqual(js("GUIDE_ISOLATIONS"), js("ISOLATIONS.map((x) => x.id)"))
        for iso in ["vm", "fenced", "unfenced"] {
            XCTAssertEqual(js("isolationById('\(iso)').control"), "\"\(WorkerLaunch.control(isolation: iso))\"", "\(iso): worker ls's words")
        }
        XCTAssertEqual(js("[isolationIdOf('Sandbox'), isolationIdOf('micro VM'), isolationIdOf('fenced'), isolationIdOf('on this Mac')]"), #"["vm","vm","fenced",null]"#)
        XCTAssertEqual(js("isolationById('vm').chip"), "\"Sandbox\"", "782: Sandbox, never micro VM")
        XCTAssertEqual(js("isolationById('unfenced').rows.manager"), #""✕ always asks you""#)
        XCTAssertEqual(js("CLOUD.later"), "true")
        let guide = try read("app/views/isolation-guide.js")
        XCTAssertTrue(pure.contains("not isolated by Dozable") && guide.contains("Not isolated by Dozable."), "elsewhere named honestly")
        // Every chip builder: no module but the chip's own (and the guide's heading) builds a `ws-iso` chip by hand.
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 }
        for f in files where !["app/components/iso-chip.js", "app/views/isolation-guide.js"].contains(f) {
            XCTAssertFalse(try read(f).contains("'ws-iso ws-iso-"), "\(f) draws an isolation chip by hand — use isolationChip")
        }
        for f in ["app/components/agent-frame.js", "app/components/ws-panel.js", "app/views/bot.js"] {
            XCTAssertTrue(try read(f).contains("isolationChip("), "\(f) draws its chips through isolationChip")
        }
        let chip = try read("app/components/iso-chip.js")
        XCTAssertTrue(chip.contains("href: guideHash(id)"), "the chip links to the guide at its choice")
        XCTAssertEqual(try read("app.js").components(separatedBy: "viewIsolationGuide").count - 1, 2, "imported and provided")
    }

    /// Add a worker: its modules served; the address parses; core/add-worker.js is pure and builds exactly the request
    /// `doz worker add` takes (only what differs from its defaults; unfenced never from a default; the tools only for a
    /// fenced Claude Code worker of its own place); the pages send exactly `worker-add` (the page) and `worker-end` (End…),
    /// nothing else sends a worker action; the page asks the plan route, the latest answer winning, and confirms unfenced.
    func testTheAddWorkerPage() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        for m in ["views/add-worker", "core/add-worker", "components/worker-end"] {
            XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served")
        }
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        ctx.evaluateScript(try read("app/core/routes.js").replacingOccurrences(of: "export ", with: ""))
        let pure = try read("app/core/add-worker.js")
        XCTAssertTrue(Self.specifiers(pure).isEmpty, "core/add-worker.js is pure: it imports nothing")
        ctx.evaluateScript(pure.replacingOccurrences(of: "export ", with: ""))
        XCTAssertNil(thrown, thrown ?? "")
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("[parse('#/w/demo/agents/new').view, parse('#/w/demo/agents/new').param]"), #"["addworker","demo"]"#)
        XCTAssertEqual(js("addWorkerHash('demo')"), ##""#/w/demo/agents/new""##)
        XCTAssertEqual(js("parse('#/w/demo/agents').tab"), #""agents""#, "the Agents tab is unchanged")
        XCTAssertEqual(js("parse('#/w/Demo/agents/new')"), "null")
        XCTAssertEqual(js("[defaultColumn(null, null), defaultColumn('vm', null), defaultColumn(null, 'vm'), defaultColumn('unfenced', 'unfenced')]"),
                       #"["fenced","vm","vm","fenced"]"#, "never unfenced from a default")
        let base = "{workspace:'w', task:'list the files', who:'anon', agent:'claude-code', place:'own', column:'fenced', picked:false, rooms:[], tools:[]"
        XCTAssertEqual(js("workerRequestFrom(" + base + "})"), #"{"workspace":"w","task":"list the files"}"#, "the CLI's defaults are not sent")
        XCTAssertEqual(js("workerRequestFrom(" + base + ", name:' carl ', agent:'codex', column:'vm', picked:true, cpus:'4', memory:'4G', rooms:['review']})"),
                       #"{"workspace":"w","task":"list the files","name":"carl","agent":"codex","isolation":"vm","cpus":4,"memory":"4G","rooms":["review"]}"#)
        XCTAssertEqual(js("workerRequestFrom(" + base + ", who:'bot', bot:'otto', name:'x', agent:'codex'})"), #"{"workspace":"w","task":"list the files","fromBot":"otto"}"#)
        XCTAssertEqual(js("workerRequestFrom(" + base + ", place:'wsa', column:'unfenced', picked:true, cpus:'2'})"), #"{"workspace":"w","task":"list the files","sandbox":"wsa"}"#)
        XCTAssertEqual(js("workerRequestFrom(" + base + ", tools:['Bash(git status:*)', 'Bash(dozchat:*)', 'Edit']})"), #"{"workspace":"w","task":"list the files","allowTools":["Bash(git status:*)"]}"#, "797: what a fenced worker has already is not sent")
        XCTAssertEqual(js("workerRequestFrom(" + base + ", tools:['Bash(git status:*)'], column:'vm'})"), #"{"workspace":"w","task":"list the files"}"#, "tools only fenced")
        XCTAssertEqual(js("['task','name','fromBot','sandbox','isolation','cpus','memory','allowTools','rooms','agent','workspace'].map(fieldSlot)"),
                       #"["task","name","who","in","where","size","size","tools","rooms","agent","top"]"#)
        XCTAssertEqual(js("[fits({workspace:'w', task:'x'.repeat(15360)}), fits({workspace:'w', task:'x'.repeat(15361)}), utf8Length('é🎬')]"), "[true,false,6]")
        XCTAssertEqual(js("FIXED_TOOLS"), "[\"" + (WorkerLaunch.defaultAllowedTools + WorkerLaunch.fencedAllowedTools).joined(separator: "\",\"") + "\"]", "the fenced allow-list, one constant")
        XCTAssertEqual(js("UNFENCED_TICK"), #""It acts as you: your files, Keychain and network""#)
        // What the pages send: the page exactly worker-add, End… exactly worker-end; nothing else a worker action.
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        let action = try NSRegularExpression(pattern: #"action: '(worker-[a-z]+)'"#)
        func sent(_ f: String) throws -> Set<String> {
            let t = try read(f)
            return Set(action.matches(in: t, range: NSRange(t.startIndex..., in: t)).map { (t as NSString).substring(with: $0.range(at: 1)) })
        }
        XCTAssertEqual(try sent("app/views/add-worker.js"), ["worker-add"])
        XCTAssertEqual(try sent("app/components/worker-end.js"), ["worker-end"])
        // (core/add-worker.js only measures the body it would be: `fits`.)
        for f in files where !["app/views/add-worker.js", "app/components/worker-end.js", "app/core/add-worker.js"].contains(f) {
            XCTAssertEqual(try sent(f), [], "\(f) sends a worker action")
        }
        let page = try read("app/views/add-worker.js")
        XCTAssertTrue(page.contains("api('worker-plan'"), "the plan route")
        XCTAssertTrue(page.contains("new AbortController()"), "the latest plan wins")
        XCTAssertTrue(page.contains("const PLAN_WAIT_MS = 300;"), "debounced 300 ms")
        XCTAssertTrue(page.contains("if (aw.f.place === 'own' && aw.f.column === 'unfenced') body.confirm = 'unfenced';"), "unfenced confirmed, only unfenced")
        XCTAssertTrue(page.contains("isolationChip(c.chip)"), "every column heading is a chip to the guide")
        XCTAssertFalse(page.contains("localStorage") || page.contains("sessionStorage"), "nothing kept in the browser")
        for f in ["app/views/ws-agents.js", "app/components/ws-panel.js"] {
            XCTAssertTrue(try read(f).contains("addWorkerLink("), "\(f): + Add a worker opens the page")
        }
        XCTAssertFalse(try read("app/views/ws-agents.js").contains("End: copy the command"), "End is the action now")
    }

    func testEveryModuleIsServedHashedAndImportedOnlyFromItsOwnLayerOrBelow() throws {
        let a = try WebAssets.load()
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource/app")
        let sources = (FileManager.default.enumerator(atPath: src.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".js") }
        let modules = a.assets.keys.filter { $0.hasPrefix("/assets/app/") }
        XCTAssertEqual(modules.count, sources.count, "one served module per source module")
        let entry = try XCTUnwrap(a.pageScript)
        // 745: the chat window's entry too — each entry's closure, both together every module.
        let chatEntry = try XCTUnwrap(a.assets.keys.first { $0.hasPrefix("/assets/chat-") && $0.hasSuffix(".js") })
        let entries: Set<String> = [entry, chatEntry]
        var reached = Set<String>()
        var queue = [entry, chatEntry]
        while let p = queue.popLast() {
            let asset = try XCTUnwrap(a.assets[p], p)
            XCTAssertEqual(asset.mimeType, "application/javascript; charset=utf-8", p)
            XCTAssertEqual(asset.cachePolicy, WebAssets.immutable, p)
            let text = String(decoding: asset.data, as: UTF8.self)
            XCTAssertFalse(text.contains("innerHTML") || text.contains("insertAdjacentHTML"), p)
            for spec in Self.specifiers(text) {
                XCTAssertTrue(spec.hasPrefix("./") || spec.hasPrefix("../"), "\(p) imports \(spec) relatively")
                let target = Self.resolve(spec, against: p)
                XCTAssertTrue(target.hasPrefix("/assets/app/"), "\(p) → \(target)")
                XCTAssertNotNil(a.assets[target], "\(p) imports \(target), which is served")
                XCTAssertTrue(target.range(of: #"-[0-9a-f]{16}\.js$"#, options: .regularExpression) != nil, "\(target) is a hashed name")
                if !entries.contains(p) {
                    let from = p.split(separator: "/")[2], to = target.split(separator: "/")[2]
                    XCTAssertLessThanOrEqual(Self.layers[String(to)]!, Self.layers[String(from)]!, "\(p) imports \(target): never up a layer")
                }
                if reached.insert(target).inserted { queue.append(target) }
            }
        }
        XCTAssertEqual(reached, Set(modules), "the entry reaches every module, and nothing else")
        if !modules.isEmpty {
            let index = String(decoding: a.assets["/"]!.data, as: UTF8.self)
            XCTAssertTrue(index.contains("<script type=\"module\" src=\"\(entry)\"></script>"), "index.html loads the entry as a module")
            let chat = String(decoding: a.assets[WebAssets.chatDocument]!.data, as: UTF8.self)
            XCTAssertTrue(chat.contains("<script type=\"module\" src=\"\(chatEntry)\"></script>"), "chat.html loads its entry as a module")
            XCTAssertTrue(chat.contains("href=\"\(a.pageStyle!)\""), "with the dashboard's stylesheet")
        }
    }

    /// A served module is its source with ONLY the import specifiers changed (to the hashed names).
    func testAServedModuleIsItsSourceWithHashedSpecifiersOnly() throws {
        let a = try WebAssets.load()
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        // 742: and the one lazy literal, its hashed vendored path back to what the source names.
        // 744: the tree's lazy literals (a module's import(), the stylesheet's quoted path) back to what the source names.
        // 792: the isometric engine's flat module, back to its lazy literal.
        // 799: a tree since engine 0.45.0 (its stack part beside it).
        let unhash = { (t: String) in t.replacingOccurrences(of: #"'/assets/vendor-isometric-engine-[0-9a-f]{16}/([A-Za-z0-9.-]+)'"#, with: "'/vendor/isometric-engine/$1'", options: .regularExpression)
            .replacingOccurrences(of: #"'/assets/vendor-space-editor-[0-9a-f]{16}/([A-Za-z0-9.-]+)'"#, with: "'/vendor/space-editor/$1'", options: .regularExpression)
            .replacingOccurrences(of: #"-[0-9a-f]{16}\.js'"#, with: ".js'", options: .regularExpression) }
        for (path, asset) in a.assets where path.hasPrefix("/assets/app/") {
            let rel = String(path.dropFirst("/assets/app/".count)).replacingOccurrences(of: #"-[0-9a-f]{16}\.js$"#, with: ".js", options: .regularExpression)
            let source = try String(contentsOf: src.appendingPathComponent("app/" + rel), encoding: .utf8)
            XCTAssertEqual(unhash(String(decoding: asset.data, as: UTF8.self)), source, rel)
        }
        let entry = String(decoding: a.assets[a.pageScript!]!.data, as: UTF8.self)
        XCTAssertEqual(unhash(entry), try String(contentsOf: src.appendingPathComponent("app.js"), encoding: .utf8))
        // 745: the chat window's entry likewise — and it imports only hashed module names.
        let chatPath = try XCTUnwrap(a.assets.keys.first { $0.hasPrefix("/assets/chat-") && $0.hasSuffix(".js") })
        let chat = String(decoding: a.assets[chatPath]!.data, as: UTF8.self)
        XCTAssertEqual(unhash(chat), try String(contentsOf: src.appendingPathComponent("chat.js"), encoding: .utf8))
        for spec in Self.specifiers(chat) {
            XCTAssertTrue(spec.hasPrefix("./app/") && spec.range(of: #"-[0-9a-f]{16}\.js$"#, options: .regularExpression) != nil, spec)
        }
    }

    // MARK: the compiler's refusals, on a scratch copy of the sources

    func compileScratch(_ change: (URL) throws -> Void) throws -> (Int32, String) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("doz-webm-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp.appendingPathComponent("Sources/DozableWeb"), withIntermediateDirectories: true)
        try fm.copyItem(at: Self.root.appendingPathComponent("Sources/DozableWeb/WebSource"), to: tmp.appendingPathComponent("Sources/DozableWeb/WebSource"))
        try fm.copyItem(at: Self.root.appendingPathComponent("Sources/DozableWeb/Resources"), to: tmp.appendingPathComponent("Sources/DozableWeb/Resources"))
        try change(tmp.appendingPathComponent("Sources/DozableWeb/WebSource"))
        // 838: the compiler compiled once per run (swiftc -O), pointed at the scratch copy.
        return try WebAssetCompiler.compile(package: tmp)
    }

    /// Writes app/<rel> and makes the entry import it (index.html loads the entry as a module).
    static func add(_ src: URL, _ rel: String, _ text: String, importFromEntry: Bool = true) throws {
        let u = src.appendingPathComponent("app/" + rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        let index = src.appendingPathComponent("index.html")
        let html = try String(contentsOf: index, encoding: .utf8)
        try Data(html.replacingOccurrences(of: "<script src=\"/app.js\" defer></script>", with: "<script type=\"module\" src=\"/app.js\"></script>").utf8).write(to: index)
        if importFromEntry {
            let entry = src.appendingPathComponent("app.js")
            try Data(("import './app/\(rel)';\n" + (try String(contentsOf: entry, encoding: .utf8))).utf8).write(to: entry)
        }
    }

    func testTheCompilerRefusesABadModuleGraph() throws {
        func refused(_ what: String, _ expect: String, _ change: (URL) throws -> Void) throws {
            let (status, out) = try compileScratch(change)
            XCTAssertNotEqual(status, 0, what)
            XCTAssertTrue(out.contains(expect), "\(what): \(out)")
        }
        // A good graph compiles (a layered pair, imported by its hashed name).
        let ok = try compileScratch { src in
            try Self.add(src, "core/zz-b.js", "export const b = 1;\n", importFromEntry: false)
            try Self.add(src, "views/zz-a.js", "import { b } from '../core/zz-b.js';\nexport const a = b;\n")
        }
        XCTAssertEqual(ok.0, 0, ok.1)
        try refused("a cycle", "an import cycle") { src in
            try Self.add(src, "core/zz-a.js", "import { b } from './zz-b.js';\nexport function a() { return b(); }\n")
            try Self.add(src, "core/zz-b.js", "import { a } from './zz-a.js';\nexport function b() { return a(); }\n", importFromEntry: false)
        }
        try refused("an import up a layer", "up a layer") { src in
            try Self.add(src, "views/zz-v.js", "export const v = 1;\n", importFromEntry: false)
            try Self.add(src, "components/zz-c.js", "import { v } from '../views/zz-v.js';\nexport const c = v;\n")
        }
        try refused("a bare specifier", "only by a relative specifier") { src in
            try Self.add(src, "core/zz-a.js", "import x from 'lodash';\nexport const a = x;\n")
        }
        try refused("an absolute specifier", "only by a relative specifier") { src in
            try Self.add(src, "core/zz-a.js", "import { x } from '/assets/app/core/x.js';\nexport const a = x;\n")
        }
        try refused("a missing module", "which does not exist") { src in
            try Self.add(src, "core/zz-a.js", "import { x } from './zz-nope.js';\nexport const a = x;\n")
        }
        try refused("a dynamic import", "uses import()") { src in
            try Self.add(src, "core/zz-a.js", "export const a = () => import('./zz-a.js');\n")
        }
        try refused("an orphan module", "never loads") { src in
            try Self.add(src, "core/zz-a.js", "export const a = 1;\n", importFromEntry: false)
        }
        try refused("a module outside the layers", "only app/<dom|core|components|views>") { src in
            try Self.add(src, "core/Bad_Name.js", "export const a = 1;\n")
        }
        try refused("an unprovided upcall", "which app.js does not provide") { src in
            try Self.add(src, "core/zz-a.js", "const nowhere = upcall('nowhere');\nexport const a = nowhere;\n")
        }
        try refused("innerHTML in a module", "uses innerHTML") { src in
            try Self.add(src, "views/zz-a.js", "export function a(el, s) { el.innerHTML = s; }\n")
        }
        try refused("an external URL in a module", "references an external URL") { src in
            try Self.add(src, "views/zz-a.js", "export const a = 'https://example.com/x.js';\n")
        }
        try refused("a module loaded as a classic script", "must load app.js as a module") { src in
            try Self.add(src, "core/zz-a.js", "export const a = 1;\n")
            let index = src.appendingPathComponent("index.html")
            let html = try String(contentsOf: index, encoding: .utf8)
            try Data(html.replacingOccurrences(of: "<script type=\"module\" src=\"/app.js\"></script>", with: "<script src=\"/app.js\" defer></script>").utf8).write(to: index)
        }
    }
    /// 745: the chat window's entry, chat.js — checked like app.js over ITS closure, and it reaches no dashboard view.
    func testTheCompilerChecksTheChatWindowsEntry() throws {
        func refused(_ what: String, _ expect: String, _ change: (URL) throws -> Void) throws {
            let (status, out) = try compileScratch(change)
            XCTAssertNotEqual(status, 0, what)
            XCTAssertTrue(out.contains(expect), "\(what): \(out)")
        }
        func prepend(_ src: URL, _ file: String, _ text: String) throws {
            let u = src.appendingPathComponent(file)
            try Data((text + (try String(contentsOf: u, encoding: .utf8))).utf8).write(to: u)
        }
        try refused("a dashboard view in the chat window", "chat.js reaches app/views/home.js — the chat window loads only chat's code") { src in
            try prepend(src, "chat.js", "import './app/views/home.js';\n")
        }
        try refused("an upcall chat.js does not provide", "which chat.js does not provide") { src in
            try Self.add(src, "core/zz-up.js", "const nowhere = upcall('zzNowhere');\nexport const a = nowhere;\n", importFromEntry: false)
            try prepend(src, "chat.js", "import './app/core/zz-up.js';\n")
            let entry = src.appendingPathComponent("app.js")
            let t = try String(contentsOf: entry, encoding: .utf8)
            try Data(("import './app/core/zz-up.js';\nconst zzNowhere = () => 0;\n" + t.replacingOccurrences(of: "provide({", with: "provide({ zzNowhere,")).utf8).write(to: entry)
        }
        try refused("a provide nothing in its closure upcalls", "chat.js provides zzExtra, which no module it loads upcalls") { src in
            let u = src.appendingPathComponent("chat.js")
            let t = try String(contentsOf: u, encoding: .utf8)
            try Data(t.replacingOccurrences(of: "provide({", with: "provide({ zzExtra,").utf8).write(to: u)
            try prepend(src, "chat.js", "const zzExtra = () => 0;\n")
        }
        try refused("an inline script in chat.html", "chat.html has an inline <script>") { src in
            let u = src.appendingPathComponent("chat.html")
            let t = try String(contentsOf: u, encoding: .utf8)
            try Data(t.replacingOccurrences(of: "</body>", with: "<script>alert(1)</script></body>").utf8).write(to: u)
        }
        try refused("chat.html loading chat.js as a classic script", "chat.html must load chat.js as a module") { src in
            let u = src.appendingPathComponent("chat.html")
            let t = try String(contentsOf: u, encoding: .utf8)
            try Data(t.replacingOccurrences(of: "<script type=\"module\" src=\"/chat.js\"></script>", with: "<script src=\"/chat.js\" defer></script>").utf8).write(to: u)
        }
        try refused("the worker's pages not the page documents", "sw.js must list its pages exactly") { src in
            let u = src.appendingPathComponent("sw.js")
            let t = try String(contentsOf: u, encoding: .utf8)
            try Data(t.replacingOccurrences(of: #"const PAGES = ["/", "/chat"];"#, with: #"const PAGES = ["/"];"#).utf8).write(to: u)
        }
        // A module only the chat window reaches compiles (app.js need not load it), and is served once.
        let ok = try compileScratch { src in
            try Self.add(src, "core/zz-only-chat.js", "export const z = 1;\n", importFromEntry: false)
            try prepend(src, "chat.js", "import './app/core/zz-only-chat.js';\n")
        }
        XCTAssertEqual(ok.0, 0, ok.1)
    }

    /// 745: the chat window — its address (pure, in JavaScriptCore), the ONE place a window is opened (core/windows.js: only
    /// Dozable's own two pages, by name; terminal.js keeps refusing everything else), unread markers that never move back,
    /// and the window's ear for its operations (open only while one runs; no timer that reads).
    func testTheChatWindowsAddressAndTheOneWayToOpenAWindow() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        ctx.evaluateScript("var opened = []; var window = { open: function (u, n, f) { opened.push([u, n, f]); return { focus: function () {} }; } };"
            + "var store = {}; var localStorage = { getItem: function (k) { return k in store ? store[k] : null; }, setItem: function (k, v) { store[k] = String(v); }, removeItem: function (k) { delete store[k]; } };")
        for f in ["app/core/routes.js", "app/core/windows.js", "app/core/chat-storage.js"] {
            ctx.evaluateScript(try read(f).replacingOccurrences(of: "export ", with: ""))
            XCTAssertNil(thrown, "\(f): \(thrown ?? "")")
        }
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("[chatWindowRoom('#/general'), chatWindowRoom('#/a_b-1'), chatWindowRoom('#/'), chatWindowRoom('#/Bad'), chatWindowRoom('#/x/y'), chatWindowRoom('')]"),
                       #"["general","a_b-1",null,null,null,null]"#)
        XCTAssertEqual(js("[chatWindowPath('general'), chatWindowName('general')]"), ##"["/chat#/general","doz-chat-general"]"##)
        XCTAssertEqual(js("[isOwnWindowPath('/chat#/general'), isOwnWindowPath('/#/w/demo/space'), isOwnWindowPath('/#/w/demo/space/watch')]"), "[true,true,true]")
        XCTAssertEqual(js("['https://example.com/', '/#/home', '/chat', '/chat#/a/b', '//evil/chat#/x', '/#/w/demo/space?x', 'javascript:alert(1)'].map(isOwnWindowPath)"),
                       "[false,false,false,false,false,false,false]")
        XCTAssertEqual(js("[openOwnWindow('/chat#/general', 'doz-chat-general', { w: 440, h: 760 }) !== null, openOwnWindow('https://example.com/', 'doz-chat-x'), openOwnWindow('/chat#/general', '_blank')]"),
                       "[true,null,null]")
        XCTAssertEqual(js("opened"), ##"[["/chat#/general","doz-chat-general","popup,width=440,height=760"]]"##, "named, a popup, never noopener (it would stop the reuse)")
        XCTAssertEqual(js("(() => { setSeen('r', 5); const a = getSeen('r'); setSeen('r', 3); const b = getSeen('r'); setSeen('r', 9); return [a, b, getSeen('r')]; })()"), "[5,5,9]",
                       "a marker only moves forward: two windows on one room never lower it")
        // The ONE place that opens: windows.js keeps the browser's open; terminal.js imports it (so it runs first) and refuses the rest.
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".js") }
        for f in files where f != "core/windows.js" {
            XCTAssertFalse(try read("app/" + f).contains("window.open("), "app/\(f) opens no window of its own (core/windows.js does)")
        }
        // The space editor's "Open in a new window": its own window, named for the workspace (a 0.52.25 bug: it called the
        // refusal terminal.js leaves in window.open, and opened nothing).
        XCTAssertTrue(try read("app/views/space-page.js").contains("openOwnWindow(location.pathname + location.hash, 'doz-space-' + name, { w: 1280, h: 860 })"))
        let term = try read("app/components/terminal.js")
        XCTAssertTrue(term.contains("import { openExternal } from '../core/windows.js';") && term.contains("window.open = function refuseToOpen() { return null; };"))
        // The ear for operations: the dashboard's stream only while one of this window's operations runs, no timer that reads.
        let ear = try read("app/core/op-stream.js")
        XCTAssertFalse(ear.contains("setInterval"))
        XCTAssertTrue(ear.contains("if (mine().length && !es && !state.signedOut) open();") && ear.contains("else if (!mine().length && es) close();"))
        XCTAssertTrue(try read("app/views/chat.js").contains("export async function chatWindow(room)"))
        let entry = try read("chat.js")
        XCTAssertFalse(entry.contains("setInterval"), "the window polls nothing")
        XCTAssertTrue(entry.contains("chatWindow(room)") && entry.contains("window.name = chatWindowName(room)"))
    }

    /// 744: the space editor's page — its two addresses (pure, in JavaScriptCore), its modules (the glue: no timer, no DOM in
    /// the data module), the guard a dirty file sets (the router's, the restart's reload, the page's own keys left alone).
    func testTheSpaceEditorsPageAndItsAddresses() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let ctx = try XCTUnwrap(JSContext())
        var thrown: String?
        ctx.exceptionHandler = { _, e in thrown = e?.toString() }
        ctx.evaluateScript(try read("app/core/routes.js").replacingOccurrences(of: "export ", with: ""))
        XCTAssertNil(thrown, thrown ?? "")
        func js(_ expr: String) -> String { ctx.evaluateScript("JSON.stringify(" + expr + ")")?.toString() ?? "?" }
        XCTAssertEqual(js("[parse('#/w/d/space').view, parse('#/w/d/space').param, parse('#/w/d/space').tab]"), #"["space","d",null]"#)
        XCTAssertEqual(js("[parse('#/w/d/space/watch').view, parse('#/w/d/space/watch').tab]"), #"["space","watch"]"#)
        XCTAssertEqual(js("[parse('#/w/d/space/x'), parse('#/w/d/space/')]"), "[null,null]")
        XCTAssertEqual(js("[canonical('#/w/d/space'), canonical('#/w/d/space/watch'), spaceHash('d'), spaceWatchHash('d')]"),
                       ##"["#/w/d/space","#/w/d/space/watch","#/w/d/space","#/w/d/space/watch"]"##)
        let a = try WebAssets.load()
        for m in ["views/space-page", "core/space-editor"] { XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/\(m)-") }, "\(m) is served") }
        let glue = try read("app/views/space-page.js").utf8.count + read("app/core/space-editor.js").utf8.count
        XCTAssertLessThanOrEqual(glue, 16384, "the editor's glue is at most 16 KB")
        let data = try read("app/core/space-editor.js")
        for banned in ["setTimeout", "setInterval", "document.", "state(text"] { XCTAssertFalse(data.contains(banned), "core/space-editor.js: \(banned)") }
        XCTAssertTrue(data.contains("onPicturesStale(") && data.contains("onAskChange("), "live from events")
        let page = try read("app/views/space-page.js")
        XCTAssertTrue(page.contains("setLeaveGuard(") && page.contains("beforeunload") && page.contains("addFeatures(['text'])"))
        XCTAssertFalse(page.contains("'sim'") || page.contains("'timeline'"), "sim and timeline are never named")
        XCTAssertTrue(try read("app/core/reconnect.js").contains("state.spaceDirty"), "a restart's reload waits for a dirty file")
        XCTAssertTrue(try read("app/views/shortcuts.js").contains(".space-editor"), "the dashboard's keys stay out of the editor")
        XCTAssertTrue(try read("index.html").contains(#"<section id="space" class="space-root""#))
    }

    /// 783: the exports are made in this browser from what this viewer read — the file (its text, byte for byte, for the YAML;
    /// the renderer's words for a drawing, as the pictures draw it) and, only when ticked, the state through the viewer's own
    /// `workspace-state` read —: no route, action, operation or write of their own; offered to whoever may read the file
    /// (never behind this Mac's own browser); downloaded as files named after the workspace; drawn by the vendored renderer,
    /// loaded only when a picture or an export needs it (the pictures' loader — no import() of its own).
    func testTheSpaceExportsAreMadeInTheBrowserFromWhatTheViewerRead() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let data = try read("app/core/space-export.js")
        XCTAssertTrue(data.contains("import { loadRenderer } from './space-pictures.js';") && !data.contains("import("))
        XCTAssertTrue(data.contains("throw new Error('The file doesn’t read here"), "a file that doesn't read is said, never drawn as a fault")
        XCTAssertTrue(data.contains("new Blob([f.text], { type: 'application/yaml' })"), "the YAML is the file's own text")
        XCTAssertTrue(data.contains("const drawn = f.picture || f.text"), "a drawing is of the file in the renderer's words")
        XCTAssertTrue(data.contains("live ? await api('workspace-state'"), "the state only when asked, through the viewer's own read")
        let calls = try NSRegularExpression(pattern: #"api\('([a-z-]+)'"#).matches(in: data, range: NSRange(location: 0, length: (data as NSString).length))
            .map { (data as NSString).substring(with: $0.range(at: 1)) }
        XCTAssertEqual(calls, ["workspace-state"], "no other read, no action")
        for banned in ["actOrThrow", "/api/v1/actions", "localStorage", "fetch("] { XCTAssertFalse(data.contains(banned), "core/space-export.js: \(banned)") }
        XCTAssertTrue(data.contains("w + (kind === 'yaml' ? '.workspace.yaml' : '.' + kind)"), "named after the workspace, NAME.workspace.yaml")
        let menu = try read("app/components/space-export.js")
        XCTAssertTrue(menu.contains("URL.createObjectURL(blob)") && menu.contains("download: name"))
        XCTAssertFalse(menu.contains("isRemote") || menu.contains("canSave"), "offered to whoever may read the file")
        let page = try read("app/views/space-page.js")
        XCTAssertTrue(page.contains("exportMenu(name, () => c.src.file)"), "in the bar, for this Mac and another computer alike")
        XCTAssertTrue(try read("app/core/space-editor.js").contains("get file() { return file; }"), "the file as last read")
    }

    /// 781: every workspace is drawn — one made without a space file from its document (`workspace-doc`, read again on each
    /// state mark, its state keyed as the document is), its hero no link (no file to edit) with `doz workspace doc NAME`;
    /// no plain-only tile or compact band left. And the chat view's empty status box is not drawn.
    func testEveryWorkspaceIsDrawnAndTheEmptyChatNoticeIsHidden() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let data = try read("app/core/space-pictures.js")
        XCTAssertTrue(data.contains("api(p ? 'workspace-doc' : 'workspace-space', { method: 'POST', json: { workspace: e.name } })"), "a plain one's picture is its document")
        XCTAssertTrue(data.contains("e.plain && !!e.text && stateDue(e)"), "its document is read again whenever its state is")
        XCTAssertTrue(data.contains("named(e.st, e.subjects)"), "its state keyed as the document is")
        for banned in ["setTimeout", "setInterval"] { XCTAssertFalse(data.contains(banned), "core/space-pictures.js: \(banned)") }
        let comp = try read("app/components/space-picture.js")
        XCTAssertFalse(comp.contains("heroNone") || comp.contains("sp-tile-sm"), "no plain-only tile or band")
        XCTAssertTrue(comp.contains("const doc = () => 'doz workspace doc ' + cur.name;") && comp.contains("open.replaceChildren(cmdLine(doc()))"))
        XCTAssertTrue(comp.contains("h('div', { class: 'ws-hero is-plain'"), "a plain hero is no link")
        XCTAssertFalse(try read("app/views/ws-home.js").contains("heroNone"))
        XCTAssertFalse(try read("app.css").contains("sp-tile-sm"))
        XCTAssertTrue(try read("app.css").contains("#chat-notice:empty { display: none; }"), "an empty status box is not drawn")
        let a = try WebAssets.load()
        XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/core/space-pictures-") })
    }

    /// 744: every token the editor's stylesheet reads (but its own --iso-* and --se-*) is the dashboard's, its own, or one its
    /// script sets on an element.
    func testTheSpaceEditorsStylesheetReadsTheDashboardsTokens() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let css = try String(contentsOf: src.appendingPathComponent("vendor/space-editor/space-editor.css"), encoding: .utf8)
        let app = try String(contentsOf: src.appendingPathComponent("app.css"), encoding: .utf8)
        let dir = src.appendingPathComponent("vendor/space-editor")
        let scripts = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".js") }
            .map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }.joined()
        let used = Set(try NSRegularExpression(pattern: #"var\((--[A-Za-z0-9-]+)"#).matches(in: css, range: NSRange(location: 0, length: (css as NSString).length))
            .map { (css as NSString).substring(with: $0.range(at: 1)) })
        XCTAssertGreaterThan(used.count, 40)
        for t in used.sorted() where !t.hasPrefix("--iso-") && !t.hasPrefix("--se-") {
            XCTAssertTrue(app.contains(t + ":") || css.contains(t + ":") || scripts.contains("\"" + t + "\""), "\(t) is defined")
        }
    }

    // MARK: 742, 744 — the space editor's build, vendored at its commit as a tree, loaded only through the lazy-import table

    static let peer = "Sources/DozableWeb/WebSource/vendor/space-editor"

    /// What ships: every vendored module, worker, style and font at its PIN's sha under ONE folder named by the PIN's sha
    /// (the layout kept — monaco/ too); references (`*.d.ts`, the state schema) never; the everything entry and the demo not
    /// vendored; its licences and notices bundled; the first load (index.html, sw.js, app.js) never names the tree; exactly
    /// two modules hold an import() — the renderer's loader and the editor's page —, each once; ghostty-web and Lucide unchanged.
    /// 792: the isometric engine (stack/1) loaded only by views/group.js's one lazy literal; a second import of it, or one
    /// elsewhere, is refused. 799: 0.45.0's <isometric-diagram> element ships as a TREE at its PIN and commit — the element
    /// and the stack part it loads beside itself (`import("./isometric-stack.js")`), served unrewritten in one folder.
    func testTheIsometricEngineShipsAsATreeAtItsPinAndLoadsOnlyFromTheGroupPage() throws {
        let a = try WebAssets.load()
        let dir = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource/vendor/isometric-engine")
        let pin = try Data(contentsOf: dir.appendingPathComponent("PIN"))
        struct V: Decodable { struct F: Decodable { let file: String; let sha256: String; let serve: String }; let commit: String; let publish: String; let pinSha256: String; let files: [F] }
        let v = try JSONDecoder().decode(V.self, from: Data(contentsOf: dir.appendingPathComponent("VENDOR.json")))
        XCTAssertEqual(v.publish, "tree")
        XCTAssertEqual(v.commit, "c8b4414556738e3cf13d80ab71876305f31a3440")   // 806: 0.49.2
        XCTAssertEqual(WebAssets.sha256Hex(pin), v.pinSha256)
        let folder = "/assets/vendor-isometric-engine-\(v.pinSha256.prefix(16))/"
        let modules = v.files.filter { $0.serve == "module" }
        XCTAssertEqual(modules.map(\.file).sorted(), ["isometric-block.js", "isometric-diagram.js", "isometric-stack.js"])
        for m in modules {
            XCTAssertTrue(String(decoding: pin, as: UTF8.self).contains(m.sha256 + "  " + m.file))
            XCTAssertEqual(a.assets[folder + m.file]?.sha256, m.sha256, "\(m.file) ships at its pin")
        }
        XCTAssertEqual(a.assets.keys.filter { $0.hasPrefix("/assets/vendor-isometric-engine-") }.count, 3, "nothing else under the tree")
        XCTAssertTrue(String(decoding: a.assets[folder + "isometric-diagram.js"]!.data, as: UTF8.self).contains("import(\"./isometric-stack.js\")"))
        // 806: 0.49's stack part loads the block part beside itself the same way.
        XCTAssertTrue(String(decoding: a.assets[folder + "isometric-stack.js"]!.data, as: UTF8.self).contains("import(\"./isometric-block.js\")"))
        let lit = "import('/vendor/isometric-engine/isometric-diagram.js')"
        let (twice, out) = try compileScratch { src in try Self.edit(src, "app/views/group.js") { $0 + "\nexport const again = () => \(lit);\n" } }
        XCTAssertNotEqual(twice, 0)
        XCTAssertTrue(out.contains("exactly once"), out)
        let (elsewhere, out2) = try compileScratch { src in try Self.add(src, "core/zz-g.js", "export const g = () => \(lit);\n") }
        XCTAssertNotEqual(elsewhere, 0)
        XCTAssertTrue(out2.contains("uses import()"), out2)
    }

    func testTheSpaceEditorShipsAsATreeAtItsPin() throws {
        let a = try WebAssets.load()
        let dir = Self.root.appendingPathComponent(Self.peer)
        let pinData = try Data(contentsOf: dir.appendingPathComponent("PIN"))
        let folder = "/assets/vendor-space-editor-\(WebAssets.sha256Hex(pinData).prefix(16))/"
        var pinned: [String: String] = [:]
        for line in String(decoding: pinData, as: UTF8.self).split(separator: "\n") { pinned[String(line.dropFirst(66))] = String(line.prefix(64)) }
        struct V: Decodable { struct F: Decodable { let file: String; let sha256: String; let serve: String }; let commit: String; let publish: String; let files: [F] }
        let v = try JSONDecoder().decode(V.self, from: Data(contentsOf: dir.appendingPathComponent("VENDOR.json")))
        XCTAssertEqual(v.publish, "tree")
        XCTAssertEqual(v.commit.count, 40)
        let shipped = v.files.filter { ["module", "worker", "style", "font"].contains($0.serve) }
        XCTAssertEqual(shipped.count, 38)
        for f in shipped {
            XCTAssertEqual(a.assets[folder + f.file]?.sha256, pinned[f.file], "\(f.file) ships at its pin, at its own path")
        }
        XCTAssertNotNil(a.assets[folder + "monaco/editor.worker.js"], "monaco/ kept")
        let tree = a.assets.keys.filter { $0.hasPrefix("/assets/vendor-space-editor-") }
        XCTAssertEqual(tree.count, 38, "nothing else under the tree")
        XCTAssertFalse(tree.contains { $0.hasSuffix(".d.ts") || $0.hasSuffix(".json") || $0.contains("/demo/") || $0.hasSuffix("/space-editor.js") || $0.contains("space-window") })
        for doc in ["/", WebAssets.serviceWorker, a.pageScript!] {
            XCTAssertFalse(String(decoding: a.assets[doc]!.data, as: UTF8.self).contains("vendor-space-editor-"), "\(doc) never names the tree")
        }
        var lazy: [String: Int] = [:]
        for (p, asset) in a.assets where p.hasPrefix("/assets/app") && p.hasSuffix(".js") {
            let t = String(decoding: asset.data, as: UTF8.self)
            let n = t.components(separatedBy: "import(").count - 1
            if n > 0 { lazy[p] = n }
        }
        // 792: and the group's page, the isometric engine.
        XCTAssertEqual(lazy.count, 3, "three modules hold an import(): \(lazy.keys.sorted())")
        XCTAssertTrue(lazy.allSatisfy { $0.value == 1 }, "each exactly once")
        // 783: the peer's export entry is not vendored (its text holds a word of the neutral check's list); the exports are
        // the renderer's (core/space-export.js, through the pictures' loader).
        XCTAssertNil(a.assets[folder + "space-export.js"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("space-export.js").path))
        let pics = try XCTUnwrap(lazy.keys.first { $0.hasPrefix("/assets/app/core/space-pictures-") })
        XCTAssertTrue(String(decoding: a.assets[pics]!.data, as: UTF8.self).contains("import('\(folder)space-render.js')"))
        let page = try XCTUnwrap(lazy.keys.first { $0.hasPrefix("/assets/app/views/space-page-") })
        let pageText = String(decoding: a.assets[page]!.data, as: UTF8.self)
        XCTAssertTrue(pageText.contains("import('\(folder)space-core.js')"))
        XCTAssertTrue(pageText.contains("'\(folder)space-editor.css'"))
        // The build's own relative loads are served unrewritten (its bytes are its pin's).
        XCTAssertTrue(String(decoding: a.assets[folder + "space-chunk-TQ4IU7Q4.js"]!.data, as: UTF8.self).contains("import(\"./space-text.js\")"))
        let web = Self.root.appendingPathComponent("Sources/DozableWeb/Resources/Web/licences")
        for l in ["space-editor", "monaco-editor", "monaco-editor__ThirdPartyNotices", "ajv", "fast-deep-equal", "yaml", "lucide-static", "README"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: web.appendingPathComponent("space-editor-LICENSES-\(l).txt").path), "\(l) ships")
        }
        XCTAssertEqual(a.assets.keys.filter { $0.hasPrefix("/assets/vendor-ghostty-") }.count, 2, "ghostty-web unchanged")
        XCTAssertEqual(a.assets.keys.filter { $0.hasPrefix("/assets/vendor-lucide-icons-") }.count, 1, "Lucide unchanged")
    }

    /// Re-pins a changed vendored file in the scratch copy (VENDOR.json, the PIN line, the PIN's sha) — so a refusal is
    /// about what the file holds, not its pin.
    static func repin(_ src: URL, _ file: String, _ data: Data) throws {
        let dir = src.appendingPathComponent("vendor/space-editor")
        let old = WebAssets.sha256Hex(try Data(contentsOf: dir.appendingPathComponent(file)))
        try data.write(to: dir.appendingPathComponent(file))
        let new = WebAssets.sha256Hex(data)
        let pin = try String(contentsOf: dir.appendingPathComponent("PIN"), encoding: .utf8).replacingOccurrences(of: old + "  " + file, with: new + "  " + file)
        try Data(pin.utf8).write(to: dir.appendingPathComponent("PIN"))
        let pinOld = try String(contentsOf: dir.appendingPathComponent("VENDOR.json"), encoding: .utf8)
        let pinSha = WebAssets.sha256Hex(Data(pin.utf8))
        let json = pinOld.replacingOccurrences(of: old, with: new)
            .replacingOccurrences(of: #""pinSha256": "[0-9a-f]{64}""#, with: "\"pinSha256\": \"\(pinSha)\"", options: .regularExpression)
        try Data(json.utf8).write(to: dir.appendingPathComponent("VENDOR.json"))
    }
    /// A tree file re-pinned with `extra` in front of its bytes.
    static func prepend(_ src: URL, _ file: String, _ extra: String) throws {
        let d = try Data(contentsOf: src.appendingPathComponent("vendor/space-editor/" + file))
        try repin(src, file, Data(extra.utf8) + d)
    }
    static func edit(_ src: URL, _ rel: String, _ f: (String) -> String) throws {
        let u = src.appendingPathComponent(rel)
        try Data(f(try String(contentsOf: u, encoding: .utf8)).utf8).write(to: u)
    }

    func testTheCompilerAdmitsThePeerVendorOnlyAtItsPinAndCommit() throws {
        func refused(_ what: String, _ expect: String, _ change: (URL) throws -> Void) throws {
            let (status, out) = try compileScratch(change)
            XCTAssertNotEqual(status, 0, what)
            XCTAssertTrue(out.contains(expect), "\(what): \(out)")
        }
        let v = "vendor/space-editor/"
        func flip(_ file: String) -> (URL) throws -> Void {
            { src in let u = src.appendingPathComponent(v + file); var d = try Data(contentsOf: u); d[d.count / 2] ^= 0x01; try d.write(to: u) }
        }
        try refused("one changed byte in a chunk", "is not the pinned file", flip("space-chunk-TQ4IU7Q4.js"))
        try refused("one changed byte in monaco.js", "is not the pinned file", flip("monaco/monaco.js"))
        try refused("one changed byte in the PIN", "is not the pinned PIN") { src in
            let u = src.appendingPathComponent(v + "PIN")
            var d = try Data(contentsOf: u); d[0] = d[0] == 0x30 ? 0x31 : 0x30; try d.write(to: u)
        }
        try refused("an unlisted LICENSES/x.txt", "does not pin") { src in
            try Data("x\n".utf8).write(to: src.appendingPathComponent(v + "LICENSES/x.txt"))
        }
        try refused("an unlisted monaco/x.js", "does not pin") { src in
            try Data("export{};\n".utf8).write(to: src.appendingPathComponent(v + "monaco/x.js"))
        }
        try refused("a listed file the PIN lacks", "is not the file its PIN names") { src in
            let x = Data("extra\n".utf8)
            try x.write(to: src.appendingPathComponent(v + "LICENSES/extra.txt"))
            try Self.edit(src, v + "VENDOR.json") { $0.replacingOccurrences(of: "\"files\": [", with: "\"files\": [\n    { \"file\": \"LICENSES/extra.txt\", \"sha256\": \"\(WebAssets.sha256Hex(x))\", \"serve\": \"reference\" },") }
        }
        try refused("a short commit", "the full 40-character hash") { src in
            try Self.edit(src, v + "VENDOR.json") { $0.replacingOccurrences(of: #""commit": "[0-9a-f]{40}""#, with: "\"commit\": \"6ca335f\"", options: .regularExpression) }
        }
        try refused("a licence off the allowlist", "is not on the allowlist") { src in
            try Self.edit(src, v + "VENDOR.json") { $0.replacingOccurrences(of: "\"licence\": \"ISC\", \"licenceFile\": \"LICENSES/yaml.txt\"", with: "\"licence\": \"GPL-3.0\", \"licenceFile\": \"LICENSES/yaml.txt\"") }
        }
        try refused("a notices file no component names", "a licence or notice no component names") { src in
            try Self.edit(src, v + "VENDOR.json") { $0.replacingOccurrences(of: #", "notices": ["LICENSES/monaco-editor__ThirdPartyNotices.txt"]"#, with: "") }
        }
        try refused("no licence index", "a licence or notice no component names") { src in
            try Self.edit(src, v + "VENDOR.json") { $0.replacingOccurrences(of: #""licenceIndex": "LICENSES/README.txt","#, with: "") }
        }
        // The structural checks, on a tree module re-pinned whole (so the refusal is about what it holds).
        try refused("a bare specifier", "imports only by") { src in try Self.prepend(src, "space-sim.js", "import\"lodash\";") }
        try refused("a ../ escape", "imports only by") { src in try Self.prepend(src, "space-sim.js", "import{x}from\"../app.js\";") }
        try refused("an unlisted target", "no listed module") { src in try Self.prepend(src, "space-sim.js", "import\"./space-nope.js\";") }
        try refused("an import() of an unlisted target", "no listed module") { src in try Self.prepend(src, "space-sim.js", "const q=()=>import(\"./space-nope.js\");") }
        try refused("a computed import(", "a computed import(") { src in try Self.prepend(src, "space-sim.js", "const q=(p)=>import(p);") }
        try refused("a URL import(", "imports only by") { src in try Self.prepend(src, "space-sim.js", "const q=()=>import(\"https://x.example/y.js\");") }
        try refused("a blob: worker", "new Worker(") { src in try Self.prepend(src, "space-sim.js", "const w=()=>new Worker('blob:x');") }
        try refused("import.meta outside new URL", "import.meta only as") { src in try Self.prepend(src, "space-sim.js", "const u=import.meta.url;") }
        try refused("new URL to an unlisted file", "names no listed worker or style") { src in try Self.prepend(src, "space-sim.js", "const u=new URL(\"nope.js\",import.meta.url);") }
        try refused("eval", "eval(") { src in try Self.prepend(src, "space-sim.js", "const e=(s)=>eval(s);") }
        try refused("a string timer", "a string timer") { src in try Self.prepend(src, "space-sim.js", "setTimeout(\"x()\",1);") }
        try refused("a CSS url() to an unlisted file", "which is no listed file of the tree") { src in try Self.prepend(src, "space-editor.css", ".x{background:url(./nope.png)}") }
        try refused("a CSS @import", "refers only to its own files") { src in try Self.prepend(src, "monaco/monaco.css", "@import \"../x.css\";") }
        // Monaco's allowances are bound to its exact bytes: one byte more and the sites they cover are refused.
        try refused("monaco.js re-pinned", "vendor/space-editor/monaco/monaco.js") { src in
            let d = try Data(contentsOf: src.appendingPathComponent(v + "monaco/monaco.js"))
            try Self.repin(src, "monaco/monaco.js", d + Data("\n".utf8))
        }
        try refused("a tree published flat", "publicName") { src in
            try Self.edit(src, v + "VENDOR.json") { $0.replacingOccurrences(of: #""publish": "tree""#, with: "\"publish\": \"flat\"") }
        }
        // Re-pinned whole (file, PIN line, PIN sha), a changed module is admitted — the pin is what admits it.
        let ok = try compileScratch { src in
            let d = try Data(contentsOf: src.appendingPathComponent(v + "space-sim.js"))
            try Self.repin(src, "space-sim.js", d + Data("\n".utf8))
        }
        XCTAssertEqual(ok.0, 0, ok.1)
    }

    /// The lazy imports: accepted only as the compiler's table's literals, each once, in its module (rewritten to the tree);
    /// refused as a second one, in another module, in a comment, as a template, a variable or another literal, and a
    /// '/vendor/…' string anywhere else.
    func testTheLazyImportsAreTheCompilersTable() throws {
        func refused(_ what: String, _ expect: String, _ change: (URL) throws -> Void) throws {
            let (status, out) = try compileScratch(change)
            XCTAssertNotEqual(status, 0, what)
            XCTAssertTrue(out.contains(expect), "\(what): \(out)")
        }
        let lit = "import('/vendor/space-editor/space-render.js')"
        let pics = "app/core/space-pictures.js", page = "app/views/space-page.js"
        let core = "import('/vendor/space-editor/space-core.js')", css = "'/vendor/space-editor/space-editor.css'"
        try refused("a second one", "exactly once") { src in try Self.edit(src, pics) { $0 + "\nexport const again = () => \(lit);\n" } }
        try refused("none", "exactly once") { src in try Self.edit(src, pics) { $0.replacingOccurrences(of: lit, with: "Promise.reject(new Error('x'))") } }
        try refused("in another module", "uses import()") { src in try Self.add(src, "core/zz-a.js", "export const a = () => \(lit);\n") }
        try refused("in a comment", "beyond its one lazy literal") { src in try Self.edit(src, pics) { $0 + "\n// later: import('./x.js')\n" } }
        try refused("a template", "beyond its one lazy literal") { src in try Self.edit(src, pics) { $0 + "\nexport const t = () => import(`/vendor/space-editor/space-render.js`);\n" } }
        try refused("a variable", "beyond its one lazy literal") { src in try Self.edit(src, pics) { $0 + "\nexport const v = (p) => import(p);\n" } }
        try refused("another literal", "beyond its one lazy literal") { src in try Self.edit(src, pics) { $0 + "\nexport const o = () => import('/vendor/space-editor/other.js');\n" } }
        try refused("a /vendor/ string in another module", "names a /vendor/ path") { src in try Self.add(src, "core/zz-a.js", "export const a = '/vendor/space-editor/space-render.js';\n") }
        // 744: the editor's page — its core and its stylesheet, each once.
        try refused("the core twice", "exactly once") { src in try Self.edit(src, page) { $0 + "\nexport const again = () => \(core);\n" } }
        try refused("the stylesheet twice", "exactly once") { src in try Self.edit(src, page) { $0 + "\nexport const again = \(css);\n" } }
        try refused("the stylesheet in a comment", "exactly once") { src in try Self.edit(src, page) { $0 + "\n// \(css)\n" } }
        try refused("the stylesheet as a template", "names a /vendor/ path") { src in try Self.edit(src, page) { $0 + "\nexport const t = `/vendor/space-editor/space-editor.css`;\n" } }
        try refused("the core in the renderer's module", "beyond its one lazy literal") { src in try Self.edit(src, pics) { $0 + "\nexport const c = () => \(core);\n" } }
        try refused("the stylesheet elsewhere", "names a /vendor/ path") { src in try Self.add(src, "views/zz-a.js", "export const a = \(css);\n") }
        try refused("the table's module missing", "does not exist") { src in
            try FileManager.default.removeItem(at: src.appendingPathComponent(pics))
            try Self.edit(src, "app.js") { $0.replacingOccurrences(of: "import './app/core/space-pictures.js';\n", with: "") }
        }
        try refused("a lazyReference nothing loads", "loads it nowhere") { src in
            try Self.edit(src, "vendor/space-editor/VENDOR.json") { $0.replacingOccurrences(of: #""file": "space-sim.js", "sha256": "([0-9a-f]{64})", "serve": "module""#,
                with: "\"file\": \"space-sim.js\", \"sha256\": \"$1\", \"serve\": \"module\", \"lazyReference\": \"/vendor/space-editor/space-sim.js\"", options: .regularExpression) }
        }
    }

    /// 859: what needs you — components/attention.js ships; it alone asks the browser for notifications and tells the daemon
    /// a session was looked at (`POST /api/v1/looked`), and the chips never show a program's message unless it is blocked or
    /// failed.
    func testTheAttentionModule() throws {
        let src = Self.root.appendingPathComponent("Sources/DozableWeb/WebSource")
        let read = { (f: String) in try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8) }
        let a = try WebAssets.load()
        XCTAssertTrue(a.assets.keys.contains { $0.hasPrefix("/assets/app/components/attention-") }, "components/attention is served")
        let att = try read("app/components/attention.js")
        XCTAssertTrue(att.contains("api('looked', { method: 'POST', json: { place, session } })"))
        XCTAssertTrue(att.contains("'(' + waitingCount + ') waiting · '"))
        let files = (FileManager.default.enumerator(atPath: src.appendingPathComponent("app").path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".js") }.map { "app/" + $0 } + ["app.js"]
        for f in files where f != "app/components/attention.js" {
            XCTAssertFalse(try read(f).contains("requestPermission"), "\(f) asks for notifications")
            XCTAssertFalse(try read(f).contains("'looked'"), "\(f) tells a look")
        }
        let chips = try read("app/components/agent-status.js")
        XCTAssertTrue(chips.contains("st.state === 'blocked' || st.state === 'error' ? st.message : null"), "the tooltip's message: blocked or error only")
    }
}
