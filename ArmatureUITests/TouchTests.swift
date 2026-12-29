import XCTest

final class TouchTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = false; app = XCUIApplication() }
    private func start(_ args: String...) { app.launchArguments = args; app.launch() }
    private func snap(_ name: String) { let s = XCTAttachment(screenshot: app.screenshot()); s.name = name; s.lifetime = .keepAlways; add(s) }
    private func thing(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    @discardableResult private func tap(_ id: String, _ file: StaticString = #filePath, _ line: UInt = #line) -> XCUIElement {
        let e = thing(id); XCTAssertTrue(e.waitForExistence(timeout: 12), "\(id) is missing", file: file, line: line); e.tap(); return e
    }
    private func openSample() { start("-fresh", "-sample", "-noopening"); tap("project-Sample scene"); XCTAssertTrue(thing("workspace").waitForExistence(timeout: 15)) }
    /// The clips on the timeline, as the accessibility tree reads them.
    private func clips() -> [String] { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'clip-'")).allElementsBoundByIndex.map(\.label).sorted() }

    func testOpeningAndFirstProject() {
        start("-fresh"); snap("opening")
        XCTAssertTrue(thing("new-project").waitForExistence(timeout: 12)); snap("home-empty")
        tap("new-project"); let f = tap("project-name"); f.typeText("Test film"); snap("new-project"); app.swipeUp(); tap("create")
        XCTAssertTrue(thing("add").waitForExistence(timeout: 12)); tap("add"); sleep(1); snap("add-menu"); tap("add-Text")
        let t = thing("text-field"); XCTAssertTrue(t.waitForExistence(timeout: 8)); t.tap(); t.typeText("Hello"); snap("text"); tap("close-sheet")
        sleep(1); snap("editor-text"); tap("close-project"); XCTAssertTrue(thing("project-Test film").waitForExistence(timeout: 12)); sleep(1); snap("home")
    }

    func testTemplateBecomesAProject() {
        start("-fresh", "-noopening"); tap("new-project"); app.swipeUp(); let t = thing("template-title")
        XCTAssertTrue(t.waitForExistence(timeout: 8)); sleep(1); snap("templates"); t.tap(); XCTAssertTrue(t.isSelected); tap("create")
        XCTAssertTrue(thing("add").waitForExistence(timeout: 12)); sleep(1); snap("template-editor"); XCTAssertGreaterThan(clips().count, 3)
    }

    func testEveryWorkspaceKeepsTheProject() {
        openSample(); sleep(1); let before = clips(); XCTAssertEqual(before.count, 3); snap("layout-start")
        for n in ["Clips", "Effects", "Nodes", "Studio", "Character", "Pocket", "Motion"] {
            tap("workspace"); let c = thing("layout-\(n)")
            for _ in 0..<5 where !(c.exists && c.isHittable) { app.swipeUp() }
            XCTAssertTrue(c.waitForExistence(timeout: 5), "no layout for \(n)"); c.tap(); if n == "Clips" { sleep(1); snap("layouts") }
            tap("close-sheet"); sleep(1); snap("layout-\(n)")
            XCTAssertEqual(clips(), before, "\(n) changed the project")
        }
    }

    func testLayoutAndThemeAreRemembered() {
        openSample(); tap("workspace"); tap("layout-Clips"); tap("close-sheet")
        tap("settings"); tap("theme-light"); sleep(1); snap("settings-light"); tap("close-sheet"); sleep(1); snap("editor-light")
        app.terminate(); start("-noopening"); XCTAssertTrue(thing("project-Sample scene").waitForExistence(timeout: 12)); sleep(1); snap("home-light")
        tap("project-Sample scene"); XCTAssertTrue(thing("workspace").waitForExistence(timeout: 12)); XCTAssertEqual(thing("workspace").value as? String, "Clips")
        tap("settings"); XCTAssertTrue(thing("theme-light").waitForExistence(timeout: 5)); XCTAssertTrue(thing("theme-light").isSelected)
        tap("theme-dark"); sleep(1); snap("settings-dark"); tap("close-sheet"); sleep(1); snap("editor-dark"); tap("workspace"); sleep(1); snap("layouts-dark"); tap("close-sheet")
        tap("close-project"); sleep(2); snap("home-dark"); tap("new-project"); sleep(1); snap("new-project-dark")
    }

    func testExportMakesAFile() {
        openSample(); tap("export"); sleep(1); snap("export"); tap("start-export"); sleep(2); snap("exporting")
        XCTAssertTrue(thing("export-done").waitForExistence(timeout: 240), "the export did not finish"); snap("exported")
    }

    func testShowcase() {
        start("-fresh", "-noopening"); tap("settings"); let s = thing("showcase"); for _ in 0..<6 where !(s.exists && s.isHittable) { app.swipeUp() }
        s.tap(); XCTAssertTrue(thing("close-showcase").waitForExistence(timeout: 8)); for i in 0..<6 { sleep(1); snap("showcase-\(i)"); app.swipeUp() }
    }
}
