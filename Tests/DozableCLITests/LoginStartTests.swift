import XCTest
@testable import DozableHost

/// 694: `doz daemon start --login-item` decides — held vs the boot time, a locked idle daemon replaced, a live one kept,
/// nothing to do when always on is off and nothing is kept.
final class LoginStartTests: XCTestCase {
    let boot = Date(timeIntervalSince1970: 1_000_000)

    func testHeldSinceThisBootStartsNothingAndAnOlderHoldIsIgnored() {
        XCTAssertEqual(LoginStart.decide(heldAt: boot.addingTimeInterval(60), bootTime: boot, daemon: nil, alwaysOn: true, keepers: 0), .held)
        XCTAssertEqual(LoginStart.decide(heldAt: boot.addingTimeInterval(-60), bootTime: boot, daemon: nil, alwaysOn: true, keepers: 0), .start,
                       "a hold from before this boot is over: the next login starts it")
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: nil, alwaysOn: true, keepers: 0), .start)
    }

    func testARunningDaemonIsLeftAloneUnlessLockedAndIdle() {
        let unlocked = LoginStart.Daemon(pid: 42, keychainLocked: nil)
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: unlocked, alwaysOn: true, keepers: 0), .running(42))
        let lockedIdle = LoginStart.Daemon(pid: 43, keychainLocked: "ssh")
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: lockedIdle, alwaysOn: true, keepers: 0), .replaceLocked(43))
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: lockedIdle, alwaysOn: false, keepers: 0), .replaceLocked(43),
                       "replaced even with always on off: a person's next command should get a daemon that can read the keychain")
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: lockedIdle, alwaysOn: true, keepers: 0, selfLocked: true), .running(43),
                       "run from ssh itself: replacing locked with locked is pointless")
        for busy in [LoginStart.Daemon(pid: 44, keychainLocked: "ssh", live: ["box"]),
                     LoginStart.Daemon(pid: 44, keychainLocked: "ssh", preparations: ["claude-code"]),
                     LoginStart.Daemon(pid: 44, keychainLocked: "ssh", fenced: ["admin"]),
                     LoginStart.Daemon(pid: 44, keychainLocked: "ssh", keepers: 1)] {
            XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: busy, alwaysOn: true, keepers: 0), .running(44),
                           "a locked daemon that serves something is left (\(busy))")
        }
    }

    func testAlwaysOnOffWithNothingKeptStartsNothing() {
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: nil, alwaysOn: false, keepers: 0), .notNeeded)
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: nil, alwaysOn: false, keepers: 1), .start)
    }

    func testTheBootTimeSeamAndTheRealOne() {
        XCTAssertEqual(LoginStart.bootTime(environment: ["DOZ_TEST_GUARD": "1", "DOZ_TEST_BOOT_TIME": "1234.5"]), Date(timeIntervalSince1970: 1234.5))
        let real = LoginStart.bootTime(environment: [:])
        XCTAssertLessThan(real, Date())
        XCTAssertGreaterThan(real, Date(timeIntervalSince1970: 1_600_000_000))
    }

    func testTheHoldAndTheLog() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("doz-ls-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DozableStore(root: root)
        XCTAssertNil(LoginStart.heldAt(store))
        LoginStart.hold(store)
        XCTAssertNotNil(LoginStart.heldAt(store))
        LoginStart.release(store)
        XCTAssertNil(LoginStart.heldAt(store))
        LoginStart.log(store, "one")
        LoginStart.log(store, "two")
        let text = try String(contentsOf: store.loginItemLog, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 2)
        XCTAssertTrue(text.contains("doz daemon start --login-item (pid \(getpid())): two"))
        // Above 256 KiB it is cut back.
        try Data(repeating: 0x41, count: DaemonLoginItem.logLimit + 10).write(to: store.loginItemLog)
        LoginStart.log(store, "three")
        let size = (try FileManager.default.attributesOfItem(atPath: store.loginItemLog.path)[.size] as? Int) ?? 0
        XCTAssertLessThan(size, 1024)
    }

    // MARK: 790b — survivors of a lost login, the hold per login

    func testADaemonInALostLoginIsReplacedFromALiveOne() {
        let me = LoginStart.Me(asid: 200, state: .live)
        let dead = LoginStart.Daemon(pid: 50, keychainLocked: nil, keepers: 2, login: .dead, loginSession: 100)
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: dead, alwaysOn: true, keepers: 0, me: me), .replaceSurvivor(50),
                       "a dead login's daemon is replaced — kept agents and all (they resume in this login)")
        let ssh = LoginStart.Daemon(pid: 51, keychainLocked: "ssh", live: ["box"], login: .background, loginSession: 101)
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: ssh, alwaysOn: true, keepers: 0, me: me), .replaceSurvivor(51),
                       "a daemon started from ssh is not a desktop login's: the login item replaces it")
        // Unknown asids: the probes alone decide.
        let unknown = LoginStart.Daemon(pid: 52, keychainLocked: nil, login: .dead, loginSession: nil)
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: unknown, alwaysOn: true, keepers: 0, me: LoginStart.Me(asid: nil, state: .live)),
                       .replaceSurvivor(52), "correct whether or not an asid is known")
    }

    func testALiveDaemonAnOlderDaemonAndTheSameLoginAreNeverSurvivors() {
        let me = LoginStart.Me(asid: 200, state: .live)
        // A daemon started from a Terminal of a live login is good (790.03 s2).
        let terminal = LoginStart.Daemon(pid: 60, keychainLocked: nil, login: .live, loginSession: 150)
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: terminal, alwaysOn: true, keepers: 0, me: me), .running(60))
        // An older daemon says nothing of its login: never replaced for it.
        let older = LoginStart.Daemon(pid: 61, keychainLocked: nil, login: nil)
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: older, alwaysOn: true, keepers: 0, me: me), .running(61))
        // The same asid is the same login: its probes failing once is not a lost login.
        let same = LoginStart.Daemon(pid: 62, keychainLocked: nil, login: .dead, loginSession: 200)
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: same, alwaysOn: true, keepers: 0, me: me), .running(62))
        // A job that is itself not in a live login replaces nothing.
        let dead = LoginStart.Daemon(pid: 63, keychainLocked: nil, login: .dead, loginSession: 100)
        for st in [LoginGeneration.State.dead, .background] {
            XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: boot, daemon: dead, alwaysOn: true, keepers: 0, me: LoginStart.Me(asid: 300, state: st)), .running(63))
        }
    }

    func testAHoldCountsOnlyInTheLoginItWasWrittenIn() {
        let held = boot.addingTimeInterval(60)
        XCTAssertEqual(LoginStart.decide(heldAt: held, heldLogin: 100, bootTime: boot, daemon: nil, alwaysOn: true, keepers: 0,
                                         me: LoginStart.Me(asid: 100, state: .live)), .held, "the same login: held")
        XCTAssertEqual(LoginStart.decide(heldAt: held, heldLogin: 100, bootTime: boot, daemon: nil, alwaysOn: true, keepers: 0,
                                         me: LoginStart.Me(asid: 200, state: .live)), .start, "a hold from a login that has ended is no hold")
        let dead = LoginStart.Daemon(pid: 70, keychainLocked: nil, login: .dead, loginSession: 100)
        XCTAssertEqual(LoginStart.decide(heldAt: held, heldLogin: 100, bootTime: boot, daemon: dead, alwaysOn: true, keepers: 0,
                                         me: LoginStart.Me(asid: 200, state: .live)), .replaceSurvivor(70),
                       "doz daemon stop's hold from the old login does not stop the replacement")
        XCTAssertEqual(LoginStart.decide(heldAt: held, heldLogin: nil, bootTime: boot, daemon: nil, alwaysOn: true, keepers: 0,
                                         me: LoginStart.Me(asid: 200, state: .live)), .held, "a marker from before 790b: the boot rule alone")
    }

    func testTheHoldRecordsItsLogin() {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("doz-ls-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DozableStore(root: root)
        LoginStart.hold(store, asid: 4242)
        XCTAssertEqual(LoginStart.heldLogin(store), 4242)
        LoginStart.hold(store, asid: nil)
        XCTAssertNil(LoginStart.heldLogin(store))
        XCTAssertNotNil(LoginStart.heldAt(store))
    }
}
