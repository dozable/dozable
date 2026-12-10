import Darwin
import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost

/// 840 (#741, #742): `doz daemon stop` finds a launched daemon the store's lock does not show; `doz daemon status` never
/// starts one; a client that lost its daemon starts none for an ended session, nor after an explicit stop; and a stop holds
/// until a person's command starts a daemon. Scratch stores only; the only processes signalled are the test's own
/// stand-ins (`perl -e 'sleep …'` carrying a launched daemon's argv for a scratch store).
final class DaemonStopStatusTests: XCTestCase {
    private var dir: URL!
    private var store: DozableStore!
    private var standIns: [Process] = []

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: "/private/tmp/dzs-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = DozableStore(root: dir.appendingPathComponent("s"))
        try store.ensureDirectory()
    }

    override func tearDownWithError() throws {
        for p in standIns where p.isRunning { p.terminate() }
        try? FileManager.default.removeItem(at: dir)
    }

    /// A process whose argv is a launched daemon's for `store` — and which is nothing but a sleep.
    private func standIn(store s: String) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", "sleep 60", "daemon", "start", "--foreground", "--launched", "--store", s, "--idle-timeout", "5"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        standIns.append(p)
        // Until the kernel shows its arguments (the perl shim may exec once).
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, DaemonProcesses.launchedStore(StubAgent.processArguments(p.processIdentifier) ?? []) == nil { usleep(20_000) }
        return p
    }

    private func held(by fd: Int32) -> Bool { fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0 }

    // MARK: stop finds a launched daemon

    func testTheLaunchedFormIsReadAndNothingElse() {
        XCTAssertEqual(DaemonProcesses.launchedStore(["/opt/doz", "daemon", "start", "--foreground", "--launched", "--store", "/s", "--idle-timeout", "5"]), "/s")
        XCTAssertEqual(DaemonProcesses.launchedStore(["/opt/doz", "host", "start", "--foreground", "--launched", "--store", "/s"]), "/s",
                       "a 0.40 build's daemon (the temporary migration still takes it)")
        XCTAssertNil(DaemonProcesses.launchedStore(["/opt/doz", "daemon", "start", "--launch-detached", "--store", "/s"]), "the launcher's intermediate is no daemon")
        XCTAssertNil(DaemonProcesses.launchedStore(["/opt/doz", "daemon", "start", "--foreground", "--store", "/s"]), "a person's --foreground daemon is in their terminal")
        XCTAssertNil(DaemonProcesses.launchedStore(["/opt/doz", "daemon", "status"]))
        XCTAssertNil(DaemonProcesses.launchedStore(["/opt/doz", "daemon", "start", "--foreground", "--launched", "--store"]))
        XCTAssertNil(DaemonProcesses.launchedStore(["daemon"]))
        XCTAssertTrue(DaemonProcesses.same(store.root.path + "/", store))
        XCTAssertFalse(DaemonProcesses.same(dir.path + "/other", store))
    }

    func testStopFindsAndStopsALaunchedDaemonThatDoesNotHoldTheLock() throws {
        let other = dir.appendingPathComponent("other").path
        let mine = try standIn(store: store.root.path)
        let theirs = try standIn(store: other)
        XCTAssertFalse(store.hostIsRunning(), "the lock says no daemon — what a stop used to answer \"no daemon is running\" to")

        let (found, others) = DaemonProcesses.split(DaemonProcesses.all(), store: store)
        XCTAssertEqual(found.map(\.pid), [mine.processIdentifier], "this store's launched daemon is found by its argv")
        XCTAssertTrue(others.contains(DaemonProcess(pid: theirs.processIdentifier, store: other)), "another store's is told apart")
        XCTAssertTrue(DaemonProcesses.otherStoreLine(DaemonProcess(pid: 9, store: other), command: "doz", verb: "stop").contains("--store"))

        let stopped = HostStop.stopUnlocked(store)
        XCTAssertEqual(stopped, [mine.processIdentifier], "stop stops it")
        mine.waitUntilExit()
        XCTAssertTrue(theirs.isRunning, "another store's daemon is never signalled")
        XCTAssertTrue(DaemonProcesses.split(DaemonProcesses.all(), store: store).mine.isEmpty)
    }

    func testStopLeavesAProcessAloneWhileADaemonHoldsTheStore() throws {
        let fd = open(store.lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        defer { close(fd) }
        XCTAssertTrue(held(by: fd))
        let p = try standIn(store: store.root.path)
        XCTAssertTrue(store.hostIsRunning())
        XCTAssertEqual(HostStop.stopUnlocked(store), [], "a daemon holds the lock: the stop goes through its socket, nothing is signalled")
        XCTAssertTrue(p.isRunning)
    }

    // MARK: status never starts one

    func testStatusStartsNoDaemonWithNoneRunning() async throws {
        let c = try XCTUnwrap(try DozableCommand.parseAsRoot(["daemon", "status", "--json", "--store", store.root.path]) as? HostStatusCommand)
        try await c.run()
        usleep(300_000)
        XCTAssertFalse(store.hostIsRunning())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.pidFile.path), "no daemon wrote its pid")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.socket.path), "no daemon listens")
        XCTAssertTrue(DaemonProcesses.split(DaemonProcesses.all(), store: store).mine.isEmpty, "no daemon process was launched")
    }

    func testStatusOfADaemonThatHoldsTheStoreButDoesNotAnswerStartsNone() async throws {
        // A daemon stopping: its socket goes first, its lock last.
        let fd = open(store.lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        defer { close(fd) }
        XCTAssertTrue(held(by: fd))
        try "4242\n".write(to: store.pidFile, atomically: true, encoding: .utf8)
        let c = try XCTUnwrap(try DozableCommand.parseAsRoot(["daemon", "status", "--json", "--store", store.root.path]) as? HostStatusCommand)
        try await c.run()                                  // reported, never an error
        usleep(300_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.socket.path))
        XCTAssertTrue(DaemonProcesses.split(DaemonProcesses.all(), store: store).mine.isEmpty, "no daemon process was launched")
        var a = DaemonAbsentStatus(store)
        a.stopping = 4242
        XCTAssertTrue(a.text.contains("does not answer (pid 4242)"))
    }

    // MARK: a client of an ended session, and after a stop, starts none

    func testTheReconnectRule() {
        XCTAssertTrue(ReconnectRule.connect(first: true, sessionEnded: false) == (true, false), "the person's own command starts one")
        XCTAssertTrue(ReconnectRule.connect(first: true, sessionEnded: true) == (true, false))
        XCTAssertTrue(ReconnectRule.connect(first: false, sessionEnded: true) == (false, true), "an ended session's client never starts one")
        XCTAssertTrue(ReconnectRule.connect(first: false, sessionEnded: false) == (true, true), "a reconnect starts one only while no stop holds (a crash)")
    }

    func testAReconnectAfterAnExplicitStopStartsNoDaemon() throws {
        LoginStart.hold(store)
        XCTAssertTrue(LoginStart.isHeld(store))
        XCTAssertThrowsError(try HostClient.connect(store: store, autostart: true, respectStop: true)) { e in
            XCTAssertEqual((e as? HostError)?.code, .unavailable)
            XCTAssertTrue((e as? HostError)?.message.contains("daemon stop") == true)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.pidFile.path))
        XCTAssertTrue(DaemonProcesses.split(DaemonProcesses.all(), store: store).mine.isEmpty, "nothing was launched")
        XCTAssertTrue(LoginStart.isHeld(store), "and the hold stays")
    }

    // MARK: an explicit stop is respected

    func testAStopHoldsWhateverRanAndUntilAPersonsCommandStartsOne() async throws {
        XCTAssertFalse(LoginStart.isHeld(store))
        let c = try XCTUnwrap(try DozableCommand.parseAsRoot(["daemon", "stop", "--json", "--store", store.root.path]) as? HostStop)
        try await c.run()
        XCTAssertTrue(LoginStart.isHeld(store), "a stop holds — always on or not, a daemon running or not")
        // The login item's look starts nothing while held, even with something kept and always on off.
        XCTAssertEqual(LoginStart.decide(heldAt: LoginStart.heldAt(store), bootTime: LoginStart.bootTime(), daemon: nil, alwaysOn: false, keepers: 1), .held)
        // A hold older than this boot is no hold.
        var env = ProcessInfo.processInfo.environment
        env["DOZ_TEST_BOOT_TIME"] = String(Date().timeIntervalSince1970 + 60)
        XCTAssertFalse(LoginStart.isHeld(store, environment: env))
        // A person's command starts one (DaemonStarter, as `HostClient.connect` without respectStop does) and lets go.
        var spawned = 0
        XCTAssertEqual(try DaemonStarter.start(store: store, locked: nil, launchctl: nil, folder: nil, wait: { _ in true },
                                               spawn: { spawned += 1; return 7 }, say: { _ in }), .spawned(7))
        XCTAssertEqual(spawned, 1)
        XCTAssertFalse(LoginStart.isHeld(store), "the next start lets go of the hold")
    }
}
