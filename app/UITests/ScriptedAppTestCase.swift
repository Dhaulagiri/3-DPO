import AppKit
import XCTest

/// Launches the app with its stand-ins and works it from outside, as a person would.
///
/// `launch` is the only place in this target that starts the app, and it always sets
/// `THREEDPO_SCRIPTED`: no agent, no Python and no slicer is started, and no link is opened.
///
/// scripts/check.sh builds these tests and never runs them. Running a UI test asks for
/// developer-tools authentication and takes over the screen, so a person starts them:
/// docs/architecture.md has the command.
@MainActor
class ScriptedAppTestCase: XCTestCase {
    /// Where designs are saved. The app makes it, with the models in it: the program that runs
    /// these tests may read any file and write none.
    let folder = "/private/tmp/3dpo-ui-tests-\(UUID().uuidString)"
    let app = XCUIApplication()
    private var hasLaunched = false

    var linksFile: String { folder + "/links.txt" }

    /// - Parameters:
    ///   - standIn: an agent that can add a base takes the place of the recorded session.
    ///   - file: a saved design to open at launch.
    func launch(standIn: Bool = false, opening file: String? = nil) throws {
        continueAfterFailure = false
        // Launching would end a copy that is already open, with whatever is unsaved in it.
        if !hasLaunched, !NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.dhaulagiri.3dpo").isEmpty {
            XCTFail("3-DPO is open. Save your designs and quit it, then run the tests again.")
            throw XCTSkip("3-DPO is open.")
        }
        hasLaunched = true
        app.launchEnvironment = ["THREEDPO_SCRIPTED": "1", "THREEDPO_SCRIPTED_FILES": folder, "THREEDPO_FAKE_LINKS_FILE": linksFile]
        if standIn { app.launchEnvironment["THREEDPO_REHEARSAL"] = folder }
        // Set for this launch only: the settings of the person whose Mac this is stay as they are.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-displayUnits", "imperial"] + (file.map { [$0] } ?? [])
        app.launch()
        XCTAssertTrue(window.waitForExistence(timeout: 20), "No window appeared.")
    }

    // MARK: finding things

    var window: XCUIElement { app.windows.firstMatch }
    var prompt: XCUIElement { app.textViews["prompt"].firstMatch }

    /// Whatever VoiceOver reads with these words in it.
    func named(_ words: String) -> XCUIElement { all("label CONTAINS %@", words).firstMatch }

    func all(_ format: String, _ words: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: format, words))
    }

    /// Plain text on screen. The Mac gives it as a text's value, and as its label if it has one.
    func text(_ words: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", words, words)).firstMatch
    }

    /// A row of the list of iterations. `state` is "current" or "undone".
    func iteration(_ number: Int, _ state: String? = nil) -> XCUIElement {
        all("label BEGINSWITH %@", "Iteration \(number), " + (state.map { "\($0), " } ?? "")).firstMatch
    }

    func expect(_ element: XCUIElement, _ what: String, within seconds: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: seconds), "Not on screen: \(what)", file: file, line: line)
    }

    func expect(_ words: String, within seconds: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        expect(named(words), "“\(words)”", within: seconds, file: file, line: line)
    }

    func expectFile(_ path: String, file: StaticString = #filePath, line: UInt = #line) {
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: path) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 20), .completed, "Not saved: \(path)", file: file, line: line)
    }

    // MARK: doing things

    func send(_ words: String) {
        prompt.click()
        app.typeText(words)
        app.typeKey(.return, modifierFlags: .command)
    }

    func showConversation() { app.typeKey("1", modifierFlags: [.command, .option]) }
    func showDesign() { app.typeKey("2", modifierFlags: [.command, .option]) }

    /// Chooses a menu command by the beginning of its name: the system adds to Undo and Redo.
    func choose(_ command: String, in menu: String, file: StaticString = #filePath, line: UInt = #line) {
        let title = app.menuBars.menuBarItems[menu]
        title.click()
        let item = title.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", command)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5) && item.isEnabled, "\(menu) > \(command) cannot be chosen.", file: file, line: line)
        item.click()
    }

    /// Scrolls the inspector down until this can be clicked.
    func reveal(_ element: XCUIElement) {
        let inspector = window.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.6))
        for _ in 0..<20 where !(element.exists && element.isHittable) { inspector.scroll(byDeltaX: 0, deltaY: -150) }
    }

    /// Goes to a file or a folder in an open or save panel, and accepts the panel.
    func accept(panelAt path: String) {
        pause()
        app.typeKey("g", modifierFlags: [.command, .shift])
        pause()
        app.typeText(path)
        pause()
        app.typeKey(.return, modifierFlags: [])
        pause()
        app.typeKey(.return, modifierFlags: [])
    }

    /// The system's panels are another program's, and take a moment to be ready for the keyboard.
    func pause(_ seconds: TimeInterval = 1) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }

    func step(_ name: String, _ body: () throws -> Void) rethrows {
        try XCTContext.runActivity(named: name) { _ in try body() }
    }

    /// The checks in the Design tab, all of them passed.
    func expectChecksPassed(file: StaticString = #filePath, line: UInt = #line) {
        showDesign()
        expect("Valid solid: passed", file: file, line: line)
        XCTAssertFalse(named(": failed").exists, "A check failed.", file: file, line: line)
        showConversation()
    }
}
