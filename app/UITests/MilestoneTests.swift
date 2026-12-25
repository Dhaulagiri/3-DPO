import XCTest

/// The nine steps of the milestone run (docs/architecture.md, "The milestone run"), done with the
/// mouse and the keyboard. The recorded Claude session plays the agent, except in step 8: no
/// recording adds a base, so the rehearsal's stand-in does.
///
/// The fake engine makes a box of any design. What is proven here is the app from outside; the
/// engine, the slicer and the agents are what scripts/acceptance.sh runs.
@MainActor
final class MilestoneTests: ScriptedAppTestCase {
    func testADesignFromPromptToPrintFile() throws {
        try launch()

        step("1. New design from a prompt") {
            send("Make a block 40 x 20 x 10 mm with a 6 mm hole straight down through the middle.")
            expect("Show iteration 1, 58 min · 4.0 g", within: 60)
            expect("Overall size: 1.57 by 0.79 by 0.39 inches")
            expect("Status: Sliced · 58 min · 4.0 g · 4.4 ft")
            expectChecksPassed()
        }

        step("2. Raise a size with its stepper") {
            choose("Show Iterations", in: "View")
            expect(iteration(1, "current"), "the first iteration")
            showDesign()
            let stepper = app.steppers["stepper-LENGTH"].firstMatch
            expect(stepper, "the stepper for Length")
            reveal(stepper)
            // Its upper arrow.
            stepper.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).click()
            expect(iteration(2, "current"), "the second iteration")
            expect("Overall size: 1.60 by 0.79 by 0.39 inches")
            expect("Status: Sliced · 59 min")
        }

        step("3. Ask about a face, chosen from the list") {
            let list = app.buttons["faces"].firstMatch, top = app.buttons["face-5"].firstMatch
            reveal(list)
            list.click()
            reveal(top)
            top.click()
            expect("Selected: Flat face on the top")
            choose("Ask About This", in: "Part")
            send("Make the hole 8 mm.")
            expect("Show iteration 3,", within: 60)
            expect("About: Flat face on the top")
            expect(iteration(3, "current"), "the third iteration")
            expectChecksPassed()
        }

        step("4. Go back two iterations") {
            iteration(1).click()
            expect(text("Viewing iteration 1 of 3"), "“Viewing iteration 1 of 3”")
            app.buttons["Restore"].firstMatch.click()
            expect(iteration(4, "current"), "a fourth iteration on top")
            for number in 1...3 { expect(iteration(number), "iteration \(number)") }
        }

        step("5. Undo, then redo") {
            choose("Undo", in: "Edit")
            expect(iteration(3, "current"), "the third iteration as the current one")
            expect(iteration(4, "undone"), "the fourth iteration, undone")
            choose("Redo", in: "Edit")
            expect(iteration(4, "current"), "the fourth iteration as the current one")
        }

        let design = folder + "/Block.3dpo"
        try step("6. Save, quit and reopen") {
            showConversation()
            expect("Show iteration 3,")
            let before = shown()
            app.typeKey("s", modifierFlags: .command)
            pause()
            app.typeKey("a", modifierFlags: .command)
            app.typeText("Block")
            accept(panelAt: folder)
            expectFile(design)

            app.typeKey("q", modifierFlags: .command)
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 20), "The app did not quit.")
            try launch(opening: design)
            expect(iteration(4, "current"), "the fourth iteration as the current one")
            expect("Show iteration 3,")
            XCTAssertEqual(shown(), before, "The history, the conversation or the part is not as it was.")
        }

        try step("7. Print file, and the link to Bambu Connect") {
            showDesign()
            app.typeKey("p", modifierFlags: [.command, .option])
            let button = app.buttons["Send to Bambu Connect"].firstMatch
            expect(button, "the Send to Bambu Connect button")
            XCTAssertFalse(FileManager.default.fileExists(atPath: linksFile), "A link was asked for before the button was pressed.")
            button.click()
            expect(text("was recorded, not sent"), "“was recorded, not sent”")
            let links = try String(contentsOfFile: linksFile, encoding: .utf8).split(separator: "\n")
            XCTAssertEqual(links.count, 1)
            let link = try XCTUnwrap(links.first.flatMap { URLComponents(string: String($0)) })
            func value(_ name: String) -> String? { link.queryItems?.first { $0.name == name }?.value }
            XCTAssertEqual(link.scheme, "bambu-connect")
            XCTAssertEqual(value("name"), "Block")
            let file = try XCTUnwrap(value("path"))
            XCTAssertTrue(file.hasSuffix(".gcode.3mf") && FileManager.default.fileExists(atPath: file), "The sliced file is not there.")
        }
    }

    /// Export Model… in the File menu, and the Files list's own button for whoever does not drag.
    func testThePartIsSavedAsAFileWithoutADrag() throws {
        try launch()
        send("Make a block 40 x 20 x 10 mm with a 6 mm hole straight down through the middle.")
        expect("Show iteration 1,", within: 60)
        step("File > Export Model…") {
            choose("Export Model", in: "File")
            pause()
            app.typeKey("a", modifierFlags: .command)
            app.typeText("Exported")
            accept(panelAt: folder)
            expectFile(folder + "/Exported.stl")
        }
        step("Save, in the list of files") {
            showDesign()
            let save = app.buttons["Save 3D Model (STL)"].firstMatch
            reveal(save)
            save.click()
            accept(panelAt: folder)
            expectFile(folder + "/Block.stl")
        }
    }

    func testAnImportedModelGetsABase() throws {
        try launch(standIn: true)
        importModel("Model.stl")
        step("8. Ask for a base") {
            expect("Overall size: 1.18 by 0.79 by 0.39 inches")
            send("Add a 2 mm thick base under this part.")
            expect("Show iteration 2,", within: 60)
            expect("Overall size: 1.18 by 0.79 by 0.47 inches")
            expectChecksPassed()
        }
    }

    func testAPartThatOverhangsGetsSupports() throws {
        try launch()
        importModel("FAKE_OVERHANG.stl")
        step("9. Turn on tree supports") {
            showDesign()
            let button = app.buttons["Turn On Tree Supports"].firstMatch
            expect(button, "the Turn On Tree Supports button")
            expect("Status: Sliced · 45 min · 3.0 g")
            reveal(button)
            button.click()
            expect("Status: Sliced · 45 min · 3.7 g · 4.1 ft · with supports")
            XCTAssertTrue(button.waitForNonExistence(timeout: 10), "The button stayed.")
            expect(app.popUpButtons.matching(NSPredicate(format: "value == 'Tree'")).firstMatch, "Tree as the choice of supports")
            showConversation()
            expect(prompt, "the prompt")
            XCTAssertFalse(named("You: ").exists, "The agent was sent something.")
        }
    }

    private func importModel(_ name: String) {
        step("Import \(name)") {
            choose("Import Model", in: "File")
            accept(panelAt: "\(folder)/\(name)")
            expect("Overall size:")
        }
    }

    /// What a reopened design has to show again, in words.
    private func shown() -> [String] {
        (1...4).map { iteration($0).label } + [named("Overall size:").label, named("Status:").label]
            + all("label BEGINSWITH %@", "You: ").allElementsBoundByIndex.map(\.label)
    }
}
