import XCTest
@testable import DozableMenuBarCore

/// 879: the menu's Sessions section (each session's Open in Terminal, and Sessions… on the picker), the list it reads
/// (`doz attach --json`), and the script a terminal runs — its quoting, the dev flavour's variables, the file it is.
/// A FAKE runner; the scripts go into a scratch folder removed at the end; nothing is opened.
final class SessionMenuTests: XCTestCase {
    var dir: URL!
    var doz: String!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sessmenu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        doz = dir.appendingPathComponent("doz").path
        try "#!/bin/sh\n".write(toFile: doz, atomically: true, encoding: .utf8)
        chmod(doz, 0o755)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    let listing = """
    {"sessions":[
      {"place":"lab","session":"claude","state":"waiting","words":"waiting on you · permission","since":"2026-12-14T10:00:00.000Z"},
      {"place":"@mac","session":"my-app","state":"your-turn","words":"your turn"},
      {"place":"@mac","session":"shell","words":"running","saved":true},
      {"place":"@mac","session":"bad name; rm","words":"x"},
      {"place":"--all","session":"x","words":"x"},
      {"session":"noplace","words":"x"}
    ]}
    """

    func snap(_ version: String? = "0.60.71", sessions: [SessionEntry]?) -> Snapshot {
        Snapshot(doz: .found(path: "/opt/homebrew/bin/doz", version: version), status: Fixture.runningWith { $0["version"] = "0.60.71" },
                 appVersion: "0.60.71", bundledAppVersion: "0.60.71", sessions: sessions)
    }

    func testTheListingKeepsTheOrderAndDropsNamesThatAreNotNames() throws {
        let rows = try XCTUnwrap(DozSessionListing.decode(Data(listing.utf8)))
        XCTAssertEqual(rows.map(\.ref.name), ["claude", "my-app", "shell"])
        XCTAssertEqual(rows[0], SessionEntry(ref: SessionRef(place: "lab", name: "claude"), state: "waiting", words: "waiting on you · permission"))
        XCTAssertNil(DozSessionListing.decode(Data("not json".utf8)))
        XCTAssertEqual(DozSessionListing.decode(Data(#"{"sessions":[]}"#.utf8)), [])
    }

    func testSessionsSectionEachRowOpensInTerminalAndSessionsOpensThePicker() throws {
        let rows = try XCTUnwrap(DozSessionListing.decode(Data(listing.utf8)))
        let items = MenuModel.items(for: snap(sessions: rows))
        let header = try XCTUnwrap(items.firstIndex { $0.kind == .header && $0.title == "Sessions" })
        XCTAssertEqual(items[header - 1].kind, .separator)
        let first = items[header + 1]
        XCTAssertEqual(first.title, "claude · lab · waiting on you · permission")
        XCTAssertNil(first.action)
        XCTAssertEqual(first.submenu, [MenuItem(kind: .action, title: "Open in Terminal", enabled: true, action: .openSession,
                                                session: SessionRef(place: "lab", name: "claude"))])
        XCTAssertEqual(items[header + 2].title, "my-app · @mac · your turn")
        XCTAssertEqual(items[header + 3].submenu?.first?.session, SessionRef(place: "@mac", name: "shell"))
        let picker = items[header + 4]
        XCTAssertEqual(picker.title, "Sessions…")
        XCTAssertEqual(picker.action, .sessionPicker)
        XCTAssertTrue(picker.enabled)
        XCTAssertNil(MenuAction.openSession.command, "the terminal runs doz, not the menu")
        XCTAssertNil(MenuAction.sessionPicker.command)
        XCTAssertNil(MenuAction.openSession.busy)
        // Before the workspaces, after Open Dashboard.
        let dash = try XCTUnwrap(items.firstIndex { $0.action == .dashboard && $0.title == "Open Dashboard" })
        XCTAssertLessThan(dash, header)
    }

    func testNoSessionsStillOffersThePickerAndAnOlderDozHasNoSection() {
        let none = MenuModel.sessionItems(for: snap(sessions: []))
        XCTAssertEqual(none.map(\.title), ["", "Sessions", "No sessions", "Sessions…"])
        XCTAssertTrue(MenuModel.sessionItems(for: snap("0.60.70", sessions: [])).isEmpty, "an older doz has no picker")
        XCTAssertTrue(MenuModel.sessionItems(for: snap(sessions: nil)).isEmpty, "not read: no section")
        XCTAssertFalse(MenuBarApp.supportsSessions(nil))
        XCTAssertFalse(MenuBarApp.supportsSessions("0.60.70"))
        XCTAssertTrue(MenuBarApp.supportsSessions("0.60.71"))
        XCTAssertTrue(MenuBarApp.supportsSessions("0.61.0"))
    }

    func testTheSectionIsCappedAndSaysHowManyMore() {
        let many = (0..<14).map { SessionEntry(ref: SessionRef(place: "@mac", name: "s\($0)"), words: "idle") }
        let items = MenuModel.sessionItems(for: snap(sessions: many))
        XCTAssertEqual(items.filter { $0.submenu != nil }.count, MenuBarApp.sessionCap)
        XCTAssertTrue(items.contains { $0.title == "4 more in Sessions…" })
        XCTAssertEqual(items.last?.action, .sessionPicker)
    }

    /// The list is asked for only with the open menu's refresh, and only from a doz with the picker; a look, not counted.
    func testTheListOnlyWhenAskedAndOnlyFromANewEnoughDoz() {
        let r = FakeRunner()
        r.answer(.version, "0.60.71\n")
        r.answer(.appStatus, #"{"bundled":{"version":"0.60.71"}}"#)
        r.answer(.status, Fixture.noDaemon)
        r.answer(.sessions, listing)
        let src = SnapshotSource(locator: DozLocator(candidates: [doz]), runner: r, appVersion: "0.60.71")
        XCTAssertNil(src.snapshot(workspaces: false).sessions)
        XCTAssertFalse(r.labels.contains("attach --json"))
        XCTAssertEqual(src.snapshot(workspaces: true).sessions?.count, 3)
        XCTAssertEqual(DozCommand.sessions.arguments, ["attach", "--json", "--no-send-anonymous-usage-stats"])
        r.answer(.sessions, "", exit: 1)
        XCTAssertNil(src.snapshot().sessions, "no answer: no section")

        let old = FakeRunner()
        old.answer(.version, "0.60.70\n")
        old.answer(.status, Fixture.noDaemon)
        old.answer(.sessions, listing)
        XCTAssertNil(SnapshotSource(locator: DozLocator(candidates: [doz]), runner: old, appVersion: "0.60.71").snapshot().sessions)
        XCTAssertFalse(old.labels.contains("attach --json"), "an older doz is never asked")
    }

    func testShellQuoting() {
        XCTAssertEqual(TerminalLaunch.shellQuote("plain"), "'plain'")
        XCTAssertEqual(TerminalLaunch.shellQuote("it's"), #"'it'\''s'"#)
        XCTAssertEqual(TerminalLaunch.shellQuote("$(rm x) `y` \"z\""), #"'$(rm x) `y` "z"'"#)
        XCTAssertEqual(TerminalLaunch.shellQuote(""), "''")
        XCTAssertEqual(TerminalLaunch.attachArguments(nil), ["attach"])
        XCTAssertEqual(TerminalLaunch.attachArguments(SessionRef(place: "@mac", name: "-x")), ["attach", "--", "@mac", "-x"])
    }

    func testTheScriptRunsThisDozWithTheDevVariables() throws {
        let text = try XCTUnwrap(TerminalLaunch.script(doz: "/Users/someone/My Tools/doz", arguments: ["attach", "--", "@mac", "it's"],
                                                       environment: ["XDG_CONFIG_HOME": "/d/config", "DOZ_STORE": "/d/store"]))
        XCTAssertEqual(text, """
        #!/bin/sh
        # Dozable: opened from the menu bar (this file removes itself).
        rm -f -- "$0"
        export DOZ_STORE='/d/store'
        export XDG_CONFIG_HOME='/d/config'
        exec '/Users/someone/My Tools/doz' 'attach' '--' '@mac' 'it'\\''s'

        """)
        XCTAssertNil(TerminalLaunch.script(doz: "doz", arguments: ["attach"]), "never a PATH search")
        XCTAssertNil(TerminalLaunch.script(doz: "/d/doz", arguments: ["attach"], environment: ["A;B": "x"]))
        XCTAssertEqual(TerminalLaunch.script(doz: "/d/doz", arguments: ["attach"]),
                       "#!/bin/sh\n# Dozable: opened from the menu bar (this file removes itself).\nrm -f -- \"$0\"\nexec '/d/doz' 'attach'\n")
    }

    /// The source writes the script for its own doz (the dev flavour's settings and store with it), owner-only; a name that
    /// is not a session's writes nothing. The script really runs as the shell reads it (a stand-in doz prints its argv).
    func testTheSourceWritesARunnableOwnerOnlyScript() throws {
        let fake = dir.appendingPathComponent("fake doz").path
        try "#!/bin/sh\nfor a in \"$@\"; do echo \"[$a]\"; done\necho \"store=$DOZ_STORE config=$XDG_CONFIG_HOME\"\n"
            .write(toFile: fake, atomically: true, encoding: .utf8)
        chmod(fake, 0o755)
        let out = dir.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let dev = MenuBarFlavour.dev(doz: fake, configHome: "/d/config", store: "/d/store")
        let src = SnapshotSource(locator: DozLocator(candidates: [fake]), runner: FakeRunner(), appVersion: "0.60.71", flavour: dev)

        let r = src.terminalScript(session: SessionRef(place: "@mac", name: "my-app"), directory: out, env: [:])
        XCTAssertNil(r.error)
        let url = try XCTUnwrap(r.url)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("dozable-attach-") && url.pathExtension == "command")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)

        let p = Process()
        p.executableURL = url
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(said, "[attach]\n[--]\n[@mac]\n[my-app]\nstore=/d/store config=/d/config\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "the script removes itself")

        let picker = try XCTUnwrap(src.terminalScript(session: nil, directory: out, env: [:]).url)
        XCTAssertTrue(try String(contentsOf: picker, encoding: .utf8).hasSuffix("exec '\(fake)' 'attach'\n"))
        try FileManager.default.removeItem(at: picker)

        XCTAssertEqual(src.terminalScript(session: SessionRef(place: "@mac", name: "a b"), directory: out, env: [:]).error, "Not a session's name")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [], "nothing left behind")
        let none = SnapshotSource(locator: DozLocator(candidates: []), runner: FakeRunner(), appVersion: "0.60.71")
        XCTAssertEqual(none.terminalScript(session: nil, directory: out, env: [:]).error, "doz is not installed")
    }
}
