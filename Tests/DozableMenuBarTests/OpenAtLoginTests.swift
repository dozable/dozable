import XCTest
@testable import DozableMenuBarCore

/// 791.B4: the menu comes back at login by default once it runs from Applications — the app alone (never the agent),
/// once, unless the person chose; their choice kept; never the dev app. Through the RECORDING service only (no
/// SMAppService, no launchctl).
final class OpenAtLoginTests: XCTestCase {
    var dir: URL!
    var doz: String!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("openatlogin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        doz = dir.appendingPathComponent("doz").path
        try "#!/bin/sh\n".write(toFile: doz, atomically: true, encoding: .utf8)
        chmod(doz, 0o755)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    var env: [String: String] {
        ["DOZ_TEST_GUARD": "1", "DOZ_TEST_LOGIN_ITEM_LOG": dir.appendingPathComponent("login.log").path,
         "DOZ_TEST_LOGIN_ITEM_STATE": dir.appendingPathComponent("login.json").path]
    }
    var logged: [String] {
        ((try? String(contentsOf: dir.appendingPathComponent("login.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func source(_ pref: OpenAtLoginPreference?, stable: Bool = true, flavour: MenuBarFlavour = .release,
                service: LoginItemService? = nil) -> SnapshotSource {
        let ctx = SnapshotSource.LoginContext(service: service ?? RecordingLoginItemService(env: env), look: LaunchdLook(program: nil),
                                              stablePlace: stable, loadedWait: 0, openAtLogin: pref)
        return SnapshotSource(locator: DozLocator(candidates: [doz]), runner: FakeRunner(), appVersion: "0.60.10", login: ctx, flavour: flavour)
    }

    func testTheDecision() {
        XCTAssertEqual(OpenAtLogin.atLaunch(choice: nil, mainApp: .notRegistered, stablePlace: true, isDev: false), .register, "the default")
        XCTAssertEqual(OpenAtLogin.atLaunch(choice: nil, mainApp: .enabled, stablePlace: true, isDev: false), .remember(.on))
        XCTAssertEqual(OpenAtLogin.atLaunch(choice: .on, mainApp: .enabled, stablePlace: true, isDev: false), .none)
        XCTAssertEqual(OpenAtLogin.atLaunch(choice: .on, mainApp: .notRegistered, stablePlace: true, isDev: false), .remember(.off),
                       "removed in System Settings: the person's choice, never registered again by itself")
        XCTAssertEqual(OpenAtLogin.atLaunch(choice: .on, mainApp: .requiresApproval, stablePlace: true, isDev: false), .none,
                       "switched off in System Settings: left as it is")
        XCTAssertEqual(OpenAtLogin.atLaunch(choice: .off, mainApp: .notRegistered, stablePlace: true, isDev: false), .none, "opted out: kept")
        XCTAssertEqual(OpenAtLogin.atLaunch(choice: nil, mainApp: .notRegistered, stablePlace: false, isDev: false), .none, "not in Applications")
        XCTAssertEqual(OpenAtLogin.atLaunch(choice: nil, mainApp: .notRegistered, stablePlace: true, isDev: true), .none, "never the dev app")
    }

    func testTheFirstLaunchRegistersTheAppAloneOnceAndRemembers() {
        let pref = MemoryOpenAtLogin()
        let src = source(pref)
        XCTAssertEqual(src.openAtLoginAtLaunch(), ["would register mainApp"])
        XCTAssertEqual(pref.choice(), .on)
        XCTAssertEqual(logged, ["would register mainApp"], "never the agent (the daemon's Start at Login stays a click)")
        XCTAssertEqual(src.openAtLoginAtLaunch(), [], "once")
        XCTAssertEqual(logged.count, 1)
    }

    func testTheOptOutIsKept() {
        let pref = MemoryOpenAtLogin()
        let src = source(pref)
        src.openAtLoginAtLaunch()
        XCTAssertNil(src.perform(.appLoginOff))
        XCTAssertEqual(pref.choice(), .off)
        XCTAssertEqual(src.openAtLoginAtLaunch(), [], "the next launch registers nothing")
        XCTAssertEqual(logged, ["would register mainApp", "would unregister mainApp"])
        XCTAssertNil(src.perform(.appLoginOn))
        XCTAssertEqual(pref.choice(), .on)
    }

    func testTurningOffStartAtLoginKeepsTheMenuAtLoginWhenThatIsTheChoice() {
        let pref = MemoryOpenAtLogin(.on)
        let src = source(pref)
        _ = src.performLogin(.loginOff)
        XCTAssertEqual(logged.suffix(1), ["would register mainApp"], "the agent and the app off, then the app on again")
        XCTAssertEqual(RecordingLoginItemService(env: env).state(), LoginServiceState(agent: .notRegistered, mainApp: .enabled))
    }

    func testNeverTheDevAppNorACopyOutsideApplications() {
        let pref = MemoryOpenAtLogin()
        XCTAssertEqual(source(pref, flavour: .dev(doz: nil, configHome: nil, store: nil), service: RefusingLoginItemService()).openAtLoginAtLaunch(), [])
        XCTAssertEqual(source(pref, stable: false).openAtLoginAtLaunch(), [])
        XCTAssertNil(pref.choice())
        XCTAssertTrue(logged.isEmpty)
        XCTAssertEqual(source(pref, stable: false).perform(.appLoginOn), "Open Menu at Login needs the copy in Applications (doz app install)")
    }

    func testTheMenuRow() {
        func row(_ st: LoginServiceState, stable: Bool = true, flavour: MenuBarFlavour = .release) -> MenuItem? {
            var s = Snapshot(doz: .found(path: "/x/doz", version: "0.60.10"), status: Fixture.status(Fixture.running), appVersion: "0.60.10", flavour: flavour)
            s.login = LoginSnapshot(service: st, stablePlace: stable)
            return MenuModel.openAtLoginItem(for: s)
        }
        let on = row(LoginServiceState(agent: .notRegistered, mainApp: .enabled))
        XCTAssertEqual(on?.title, "Open Menu at Login")
        XCTAssertEqual(on?.checked, true)
        XCTAssertEqual(on?.action, .appLoginOff)
        XCTAssertEqual(row(.none)?.action, .appLoginOn)
        XCTAssertEqual(row(.none)?.checked, false)
        XCTAssertNil(row(.none, stable: false))
        XCTAssertNil(row(.none, flavour: .dev(doz: nil, configHome: nil, store: nil)))
    }
}
