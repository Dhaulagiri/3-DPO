import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing

// Inside `UnitsTests`, which is serialized, because both type into fields: suites side by side take
// the keyboard focus from each other.
extension UnitsTests {
    /// What the window says about a downloaded model, and what its controls ask for.
    @MainActor @Suite(.serialized) struct AttributionTests {
        private static let credit = SourceAttribution(title: "Generated Knob", designer: "Test Designer", licence: "BY-NC-ND")
        private static let measurement = MeshMeasurement(
            size: [50.8, 50.8, 25.4], volume: 16387.064, triangles: 12, bodies: 1, flatBottomArea: 645.16,
            openings: [CircularOpening(axis: "z", centre: [0, 0, 12.7], diameter: 12.7), CircularOpening(axis: "x", centre: [25.4, 0, 12.7], diameter: 6.35)])

        // MARK: the licence in words

        @Test(arguments: [
            (LicenceTerms(sharing: .allowed, requiresCredit: true, allowsCommercialUse: nil), "You may share a changed version of this model.", false),
            (LicenceTerms(sharing: .underTheSameLicence, requiresCredit: true, allowsCommercialUse: nil), "under this same license", false),
            (LicenceTerms(sharing: .onlyOnMakerWorld, requiresCredit: false, allowsCommercialUse: nil), "on MakerWorld, and nowhere else", true),
            (LicenceTerms(sharing: .forbidden, requiresCredit: true, allowsCommercialUse: nil), "You may not share a changed version", true),
            (LicenceTerms.unknown, "take it that you may not share", true),
        ])
        func eachLicenceIsSaidPlainlyAndWarnsWhenItShould(terms: LicenceTerms, says: String, warns: Bool) throws {
            let words = LicenceWords(source: Self.credit, terms: terms)
            #expect(words.sharing.contains(says))
            #expect(words.lines.contains { $0.contains("credit Test Designer") } == (terms.requiresCredit && terms.sharing != .unknown))
            let state = DesignState(source: Self.credit, sourceTerms: terms)
            let warning = SharingWarning(for: state)
            #expect((warning != nil) == warns)
            if let warning {
                #expect(warning.title.contains("Generated Knob") && warning.message.contains("Test Designer") && warning.message.contains(says))
            }
        }

        @Test func aLicenceNobodyWorkedOutIsUnknown() {
            #expect(SharingWarning(for: DesignState(source: SourceAttribution()))?.message.contains("License: Not stated.") == true)
            #expect(SharingWarning(for: DesignState(source: SourceAttribution()))?.message.contains("does not say what its license is") == true)
            #expect(LicenceWords(source: Self.credit, terms: nil).sharing.contains("does not know this license"))
            #expect(SharingWarning(for: DesignFixtures.tray()) == nil, "the user's own design")
        }

        /// Shortcuts has the same rule as the window, and refuses where the window would ask.
        @Test func aShortcutIsRefusedWhereTheWindowAsks() throws {
            let refusal = try #require(SharingWarning(source: Self.credit, terms: nil)).refusal
            #expect(refusal.contains("Generated Knob") && refusal.contains("nothing was exported") && refusal.contains("window"))
            #expect(SharingWarning(source: nil, terms: nil) == nil)
            let free = LicenceTerms(sharing: .allowed, requiresCredit: true, allowsCommercialUse: true)
            #expect(SharingWarning(source: Self.credit, terms: free) == nil)
        }

        @Test func returnAndEscapeDoNotExport() throws {
            let alert = try #require(SharingWarning(for: DesignFixtures.importedMesh())).alert(.export)
            #expect(alert.buttons.map(\.title) == ["Cancel", "Export Anyway"])
            #expect(alert.buttons[0].keyEquivalent == "\r" || alert.buttons[0].keyEquivalent == "\u{1b}")
            #expect(alert.buttons[1].keyEquivalent == "")
        }

        @Test func onlyExportAnywayGoesOn() {
            /// Whether it went on, and whether it asked.
            func confirm(_ state: DesignState, answer: NSApplication.ModalResponse) -> (went: Bool, asked: Bool) {
                var result = (went: false, asked: false)
                SharingWarning.confirm(.export, of: state, asking: { _, reply in
                    result.asked = true
                    reply(answer)
                }, then: { result.went = true })
                return result
            }
            #expect(confirm(DesignFixtures.importedMesh(), answer: .alertFirstButtonReturn) == (false, true))
            #expect(confirm(DesignFixtures.importedMesh(), answer: .cancel) == (false, true))
            #expect(confirm(DesignFixtures.importedMesh(), answer: .alertSecondButtonReturn) == (true, true))
            #expect(confirm(DesignFixtures.tray(), answer: .cancel) == (true, false))
        }

        // MARK: the page link

        @Test func thePageIsOpenedOnlyByAClick() async throws {
            let state = DesignFixtures.importedMesh()
            state.source?.pageLink = "https://example.com/models/1"
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            #expect(window.links.opened.isEmpty)
            try await window.press("Open the model’s page")
            #expect(window.links.opened.map(\.absoluteString) == ["https://example.com/models/1"])
            try await window.press("Remove the page link")
            #expect(window.actions.calls == [.setSourcePageLink(nil)])
            #expect(window.links.opened.count == 1)
        }

        @Test func aPastedLinkIsKeptOnlyIfItIsAWebAddress() async throws {
            let window = await TestWindow(DesignFixtures.importedMesh(), layout: WindowLayout(segment: .design))
            try await window.type("bambu-connect://import-file?path=x", into: "Paste the model’s page link")
            #expect(window.actions.calls.isEmpty)
            #expect(window.accessibleElements().contains { $0.name == "That is not the address of a web page." })
            try await window.type("https://example.com/models/1?key=secret", into: "Paste the model’s page link")
            #expect(window.actions.calls == [.setSourcePageLink("https://example.com/models/1")])
            #expect(window.links.opened.isEmpty)
        }

        /// A file's words are shown as they are, whatever they would mean to a view that reads markup.
        @Test func theFilesWordsAreNeverMarkup() async {
            let state = DesignFixtures.importedMesh()
            state.source?.title = "[Click me](https://example.invalid)"
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            #expect(window.accessibleElements().contains { $0.name.contains("[Click me](https://example.invalid)") })
            #expect(window.links.opened.isEmpty)
        }

        // MARK: whose print settings

        @Test func theUserChoosesWhatToDoWithTheDesignersCommands() async throws {
            for (button, choice) in [("Go Ahead with the Designer’s Commands", ProjectSettings.designers), ("Slice the Shape Alone", .apps)] {
                let state = DesignFixtures.importedMesh()
                state.projectPrint = ProjectPrint(layerCommands: 2, choice: nil)
                let window = await TestWindow(state, layout: WindowLayout(segment: .design))
                #expect(window.accessibleElements().contains { $0.name.contains("printer commands its designer added at certain layers") })
                #expect(window.actions.calls.isEmpty)
                try await window.press(button)
                #expect(window.actions.calls == [.chooseProjectSettings(choice)])
            }
        }

        // MARK: changing the model

        @Test func whatIsTypedBecomesMillimetres() {
            func typed(_ text: String, _ units: DisplayUnits = .imperial, shown: Double? = nil) -> Double? {
                LengthField.millimetres(typed: text, in: units, shown: shown)
            }
            #expect(typed("0.1") == 2.54 && typed("0.1", .metric) == 0.1 && typed(" 2 ") == 50.8)
            #expect(typed("0.079", shown: 2) == 2, "the field still says what it was given")
            #expect(typed("1/2") == 12.7 && typed("2 mm") == 2 && typed("2 in", .metric) == 50.8)
            for nonsense in ["", "abc", "1/0", "2 cm"] { #expect(typed(nonsense) == nil, "\(nonsense)") }
        }

        @Test func aBaseIsAskedForInInchesAndMadeInMillimetres() async throws {
            let window = await TestWindow(DesignFixtures.importedMesh(), layout: WindowLayout(segment: .design))
            try await window.press("Add Base")
            #expect(window.actions.calls == [.changeModel(.addBase(thickness: 2, margin: 0))], "untouched, it is 2 mm to the digit")
            try await window.type("0.125", into: "Base thickness")
            try await window.type("0.5", into: "Base margin")
            try await window.press("Add Base")
            #expect(window.actions.calls.last == .changeModel(.addBase(thickness: 3.175, margin: 12.7)))

            try await window.type("3/16", into: "Base thickness")
            try await window.type("3 mm", into: "Base margin")
            try await window.press("Add Base")
            #expect(window.actions.calls.last == .changeModel(.addBase(thickness: 4.7625, margin: 3)))
            #expect(window.views(NSTextField.self).map(\.stringValue).contains("0.1875"), "written the way the field writes it")
            try await window.type("0.5", into: "Base margin")

            window.state.units = .metric
            await window.settle()
            try await window.type("4", into: "Base thickness")
            try await window.press("Add Base")
            #expect(window.actions.calls.last == .changeModel(.addBase(thickness: 4, margin: 12.7)))
        }

        @Test func scalingAndMeasuring() async throws {
            let window = await TestWindow(DesignFixtures.importedMesh(), layout: WindowLayout(segment: .design))
            try await window.press("Measure and Find Openings")
            #expect(window.actions.calls == [.changeModel(.measure)])
            try await window.type("4", into: "Longest side")
            try await window.press("Scale to This Size")
            #expect(window.actions.calls.last == .changeModel(.scale(.longestSide(101.6))))
        }

        @Test func aPegIsMadeForTheOpeningThatWasMeasured() async throws {
            let state = DesignFixtures.importedMesh()
            state.measurement = Self.measurement
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            let said = window.accessibleElements().map(\.name)
            #expect(said.contains { $0.contains("1 cu in") } && said.contains { $0.contains("1 sq in") })
            #expect(ChangeModelSection.name(of: Self.measurement.openings[1], at: 1, in: .imperial) == "B: 0.25 in across, along X")
            #expect(ChangeModelSection.place(of: Self.measurement.openings[1], in: .imperial) == "Its center is at X 1 in, Y 0 in, Z 0.5 in")
            try await window.type("0.01", into: "Clearance")
            try await window.press("Make a Peg for This Opening")
            #expect(window.actions.calls == [.changeModel(.fitTo(opening: 0, clearance: 0.254))])
        }

        @Test func aDesignThatIsNotAModelFileHasNoneOfThis() async {
            let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
            let said = window.accessibleElements().map(\.name)
            #expect(!said.contains("Add Base") && !said.contains("Source"))
        }
    }
}

extension TestWindow {
    /// The first element of the inspector with this name and one of these roles.
    private func element(named name: String, roles: Set<String>) throws -> NSObject {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        func ask(_ object: NSObject, _ message: String) -> Any? {
            object.responds(to: Selector((message))) ? object.perform(Selector((message)))?.takeUnretainedValue() : nil
        }
        func find(_ object: Any, _ depth: Int) -> NSObject? {
            guard depth < 60, let element = object as? NSObject else { return nil }
            let names = ["accessibilityLabel", "accessibilityTitle", "accessibilityPlaceholderValue"].compactMap { ask(element, $0) as? String }
            if let role = ask(element, "accessibilityRole") as? String, roles.contains(role), names.contains(name) { return element }
            for child in ask(element, "accessibilityChildren") as? [Any] ?? [] {
                if let found = find(child, depth + 1) { return found }
            }
            return nil
        }
        return try #require(find(window.contentView!, 0), "no \(roles) named \(name)")
    }

    /// Presses a button or a link as VoiceOver would.
    func press(_ name: String) async throws {
        let button = try element(named: name, roles: ["AXButton", "AXLink"])
        #expect((button as? any NSAccessibilityProtocol)?.accessibilityPerformPress() ?? (button.perform(Selector(("accessibilityPerformPress"))) != nil))
        await settle()
    }

    /// Types into a field as a person would: focus, replace what is there, Return.
    func type(_ text: String, into name: String) async throws {
        let fields = views(NSTextField.self, in: controller.panes.inspectorItem.viewController.view).filter(\.isEditable)
        let field = try #require(fields.first { [$0.placeholderString, $0.accessibilityLabel()].contains(name) }, "\(fields.map { "\($0.placeholderString ?? "-")|\($0.accessibilityLabel() ?? "-")" })")
        #expect(window.makeFirstResponder(field))
        await settle()
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        await settle()
        window.makeFirstResponder(nil)
        await settle()
    }
}
