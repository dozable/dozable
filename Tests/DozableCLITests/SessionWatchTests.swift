import Foundation
import DozableKit
import XCTest
@testable import DozableHost
@testable import DozableCLI

/// 882: watching this Mac's sessions without polling — the public wire (golden lines, never the program's text), the
/// filter (a status set while the snapshot was made is told once; nothing stale or repeated), the daemon's order
/// (subscribe, then snapshot), the request counters, the CLI's exits and the attach client's folder tick.
final class SessionWatchTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("doz-watch-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func at(_ t: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + t) }

    private func status(_ s: String, _ state: ProgramStatus.State, kind: ProgramStatus.Kind? = nil, message: String? = nil,
                        title: String? = nil, at t: TimeInterval) -> SessionStatus {
        SessionStatus(session: s, state: state, app: "claude", kind: kind, message: message, title: title, updatedAt: at(t))
    }

    private func event(_ s: String, _ st: SessionStatus?, place: String = MacPlace.name, ended: Bool = false, time: TimeInterval = 0) -> HostEvent {
        var e = HostEvent(kind: .sessionStatus, sandbox: place, text: "x", time: at(time))
        e.session = s
        e.sessionStatus = st
        if ended { e.ended = true }
        return e
    }

    // MARK: the public wire

    func testTheGoldenLines() {
        XCTAssertEqual(SessionWatchWire.hello(place: "@mac", daemon: "0.60.72"),
                       #"{"type":"hello","stream":"sessions-watch","v":1,"place":"@mac","daemon":"0.60.72"}"#)
        let snap = SessionWatchSnapshot(place: "@mac", daemon: "0.60.72", sessions: [
            .init(name: "S", ended: false, status: status("S", .working, message: "SECRET-MESSAGE", title: "SECRET-TITLE", at: 0)),
            .init(name: "T", ended: true, status: nil),
        ])
        XCTAssertEqual(SessionWatchWire.snapshot(snap),
                       #"{"type":"snapshot","sessions":[{"name":"S","ended":false,"status":{"state":"working","kind":null,"app":"claude","updatedAt":"2027-01-15T08:00:00.000Z"}},{"name":"T","ended":true,"status":null}]}"#)
        XCTAssertEqual(SessionWatchWire.status(session: "S", status("S", .blocked, kind: .permission, message: "rm -rf SECRET", at: 1.5)),
                       #"{"type":"status","session":"S","status":{"state":"blocked","kind":"permission","app":"claude","updatedAt":"2027-01-15T08:00:01.500Z"}}"#)
        XCTAssertEqual(SessionWatchWire.status(session: "S", nil), #"{"type":"status","session":"S","status":null}"#)
        XCTAssertEqual(SessionWatchWire.ended(session: "S"), #"{"type":"ended","session":"S"}"#)
        XCTAssertEqual(SessionWatchWire.unsupported, #"{"type":"unsupported"}"#)
        XCTAssertEqual(SessionWatchWire.line(event("S", nil, ended: true)), #"{"type":"ended","session":"S"}"#)
        XCTAssertNil(SessionWatchWire.line(HostEvent(kind: .note, sandbox: "@mac", text: "x")))
    }

    func testTheWireNeverCarriesTheProgramsText() throws {
        let s = status("S", .blocked, kind: .question, message: "SECRET-MESSAGE", title: "SECRET-TITLE", at: 0)
        let lines = [SessionWatchWire.snapshot(SessionWatchSnapshot(place: "@mac", daemon: "t", sessions: [.init(name: "S", ended: false, status: s)])),
                     SessionWatchWire.status(session: "S", s)]
        for l in lines {
            XCTAssertFalse(l.contains("SECRET"), l)
            XCTAssertFalse(l.contains("message") || l.contains("title"), l)
            XCTAssertFalse(l.contains("\n"), l)
            XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any], l)
            XCTAssertTrue(l.hasPrefix(#"{"type":"#), "type first: \(l)")
        }
    }

    func testANameIsEscaped() throws {
        let l = SessionWatchWire.ended(session: "a\"b\\c")
        let o = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: String])
        XCTAssertEqual(o["session"], "a\"b\\c")
    }

    // MARK: the filter

    func testTheFilterTellsEachChangeOnce() {
        let snap = SessionWatchSnapshot(place: "@mac", daemon: "t", sessions: [.init(name: "S", ended: false, status: status("S", .working, at: 10))],
                                        takenAt: at(11))
        var f = SessionWatchFilter(snap)
        XCTAssertNil(f.pass(event("S", status("S", .working, at: 5))), "buffered while the snapshot was made, older: dropped")
        XCTAssertNil(f.pass(event("S", status("S", .working, at: 10))), "the snapshot's own report: dropped")
        XCTAssertNil(f.pass(event("S", status("S", .working, at: 10))), "an attention-only change (same report): dropped")
        XCTAssertNotNil(f.pass(event("S", status("S", .idle, at: 12))), "newer: told")
        XCTAssertNil(f.pass(event("S", status("S", .idle, at: 12))), "…once")
        XCTAssertNotNil(f.pass(event("S", nil)), "cleared: told")
        XCTAssertNil(f.pass(event("S", nil)), "…once")
        XCTAssertNil(f.pass(event("U", nil)), "a session never told: nothing to clear")
        XCTAssertNotNil(f.pass(event("N", status("N", .working, at: 13))), "a session the snapshot did not have")
        XCTAssertNil(f.pass(event("S", status("S", .done, at: 14), place: "box")), "a sandbox's session: never")
        XCTAssertNil(f.pass(HostEvent(kind: .note, sandbox: MacPlace.name, text: "x")), "not a status: never")
    }

    func testEndedIsToldOnceAndAStaleReportAfterItIsDropped() {
        let snap = SessionWatchSnapshot(place: "@mac", daemon: "t", sessions: [
            .init(name: "S", ended: false, status: status("S", .working, at: 10)),
            .init(name: "E", ended: true, status: nil),
        ], takenAt: at(20))
        var f = SessionWatchFilter(snap)
        XCTAssertNil(f.pass(event("E", nil, ended: true)), "ended in the snapshot already")
        XCTAssertNil(f.pass(event("E", status("E", .working, at: 15))), "the ended program's report, replayed: dropped")
        XCTAssertNotNil(f.pass(event("S", nil, time: 21)), "the end clears working")
        XCTAssertNotNil(f.pass(event("S", nil, ended: true, time: 21)), "ended: told")
        XCTAssertNil(f.pass(event("S", nil, ended: true, time: 21)), "…once")
        XCTAssertNotNil(f.pass(event("E", status("E", .working, at: 30))), "a new program under the name (a restart): told")
        XCTAssertNotNil(f.pass(event("S", status("S", .working, at: 31))), "…the same report as before the end, from a new program: told")
    }

    // MARK: the daemon's order

    /// A status set between the subscription and the snapshot is delivered once, after the snapshot.
    func testSubscribeThenSnapshotLosesNothing() async throws {
        let core = HostCore(store: DozableStore(root: root), readOnly: true, version: "t")
        let s1 = status("held", .working, at: 0)
        let (snapshot, events) = await core.sessionWatchStart(beforeSnapshot: {
            await core.setStatus(MacPlace.name, session: "held", s1)
        })
        XCTAssertEqual(snapshot.place, MacPlace.name)
        XCTAssertEqual(snapshot.daemon, "t")
        XCTAssertFalse(snapshot.sessions.contains { $0.name == "held" }, "no holder: not in the scratch store's rows")
        await core.refreshAttention(MacPlace.name, session: "held", force: true)     // the same report again
        await core.setStatus("box", session: "main", status("main", .done, at: 1))   // a sandbox's
        await core.setStatus(MacPlace.name, session: "held", status("held", .idle, at: 2))
        var filter = SessionWatchFilter(snapshot)
        var told: [String] = []
        for await e in events {
            if let out = filter.pass(e), let line = SessionWatchWire.line(out) { told.append(line) }
            if told.count == 2 { break }
        }
        XCTAssertEqual(told.count, 2)
        XCTAssertTrue(told[0].contains(#""session":"held","status":{"state":"working""#), told[0])
        XCTAssertTrue(told[1].contains(#""state":"idle""#), told[1])
    }

    func testAnEndedEventNeverReachesAnEventsStreamFilter() {
        // `doz events` filters what it forwards; an `ended` event is a session-watch stream's alone.
        let e = event("S", nil, ended: true)
        XCTAssertEqual(e.ended, true)
        let plain = event("S", nil)
        XCTAssertNil(plain.ended, "an ordinary status event carries no ended field (its JSON is unchanged)")
        let json = String(decoding: try! HostWire.encoder.encode(plain), as: UTF8.self)
        XCTAssertFalse(json.contains("ended"), json)
    }

    func testSessionWatchIsDozablesOwnAndCarriesItsVersion() {
        XCTAssertEqual(ActionClasses.classify(HostRequest(.sessionWatch, name: MacPlace.name)), .dozableOwn, "as sessions")
        XCTAssertEqual(HostOp.sessionWatch.rawValue, "session-watch")
        var r = HostRequest(.sessionWatch, name: MacPlace.name)
        r.v = HostProtocol.sessionWatchVersion
        XCTAssertNil(HostProtocol.refusal(r))
        r.v = HostProtocol.sessionWatchVersion + 1
        XCTAssertEqual(HostProtocol.refusal(r)?.code, .version)
    }

    // MARK: the request counters

    func testRequestCountsGoUpPerOp() {
        let c = RequestCounts()
        XCTAssertEqual(c.snapshot, [:])
        c.count(.sessions); c.count(.sessions); c.count(.ping); c.count(.sessionWatch)
        XCTAssertEqual(c.snapshot, ["sessions": 2, "ping": 1, "session-watch": 1])
    }

    func testAnOlderDaemonsStatusDecodesWithoutRequests() throws {
        let old = #"{"version":"0.60.0","protocolVersion":6,"pid":3,"startedAt":"2026-12-01T00:00:00.000Z","store":"/s","idleTimeoutMinutes":0,"liveSandboxes":[],"connections":1}"#
        let st = try HostWire.decoder.decode(HostStatus.self, from: Data(old.utf8))
        XCTAssertNil(st.requests)
        let new = #"{"version":"0.60.72","protocolVersion":7,"pid":3,"startedAt":"2026-12-01T00:00:00.000Z","store":"/s","idleTimeoutMinutes":0,"liveSandboxes":[],"connections":1,"requests":{"sessions":12,"ping":3}}"#
        XCTAssertEqual(try HostWire.decoder.decode(HostStatus.self, from: Data(new.utf8)).requests, ["sessions": 12, "ping": 3])
    }

    // MARK: the CLI and the attach client

    func testAnOlderDaemonsRefusalIsNotImplemented() {
        XCTAssertEqual(SessionWatchExit.forRefusal(.invalid), 7, "an older daemon cannot read the op")
        XCTAssertEqual(SessionWatchExit.forRefusal(.version), 7, "an older protocol")
        XCTAssertEqual(SessionWatchExit.forRefusal(.notImplemented), 7, "a build without sessions on this Mac")
        XCTAssertEqual(SessionWatchExit.forRefusal(.unavailable), 6)
        XCTAssertEqual(SessionWatchExit.forRefusal(.usage), 64)
    }

    func testTheFrameFolderIsReadLocally() {
        XCTAssertEqual(FrameFolderRefresh.decide(rowPid: 4242, failedPid: nil), .local(4242), "a known pid: read locally, no daemon")
        XCTAssertEqual(FrameFolderRefresh.decide(rowPid: 4242, failedPid: 4242), .keep, "its read failed and the row still names it: nothing")
        XCTAssertEqual(FrameFolderRefresh.decide(rowPid: 4243, failedPid: 4242), .local(4243), "a new pid (a restart): read it")
        XCTAssertEqual(FrameFolderRefresh.decide(rowPid: nil, failedPid: nil), .keep, "no pid (a sandbox, not running): nothing")
        XCTAssertEqual(FrameFolderRefresh.decide(rowPid: 0, failedPid: nil), .keep)
        // The local read itself: this process's folder, as the daemon's row would say it.
        let me = Int(getpid())
        XCTAssertEqual(MacSessions.processFolder(me).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path)
    }
}
