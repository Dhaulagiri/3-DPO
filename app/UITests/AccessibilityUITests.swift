import XCTest

/// What only a program outside the app can check: the system's own accessibility audit, and where
/// the keyboard goes.
@MainActor
final class AccessibilityUITests: ScriptedAppTestCase {
    /// The audit also reports on the system's own controls, so what it finds is to be read and
    /// judged. Each finding is a failure of its own, with the element's name in it.
    func testTheSystemsAudit() throws {
        try launch()
        continueAfterFailure = true
        try step("An empty design") { try app.performAccessibilityAudit() }
        send("Make a block 40 x 20 x 10 mm with a 6 mm hole straight down through the middle.")
        expect("Show iteration 1,", within: 60)
        try step("The conversation, with the iterations") {
            choose("Show Iterations", in: "View")
            expect(iteration(1), "the first iteration")
            try app.performAccessibilityAudit()
        }
        try step("The Design tab") {
            showDesign()
            expect("Valid solid")
            try app.performAccessibilityAudit()
        }
    }

    func testTheKeyboardLeavesThePromptAndSelectsFaces() throws {
        try launch()
        send("Make a block 40 x 20 x 10 mm with a 6 mm hole straight down through the middle.")
        expect("Show iteration 1,", within: 60)

        prompt.click()
        app.typeText("one")
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertEqual(prompt.value as? String, "one", "Tab was typed and did not leave the prompt.")

        app.typeKey("]", modifierFlags: [.command, .option])
        expect("Selected: Flat face on the left")
        app.typeKey("]", modifierFlags: [.command, .option])
        expect("Selected: Flat face on the right")
        app.typeKey("a", modifierFlags: [.command, .shift])
        app.typeText(" two")
        XCTAssertTrue((prompt.value as? String)?.contains("two") == true, "Ask About This did not put the keyboard in the prompt.")
    }
}
