import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// The view of the sliced print's layers, in the window.
@MainActor @Suite(.serialized) struct LayerTests {
    /// The tray, sliced in green and from half its height up in black, with supports and a prime tower.
    static func slicedTray(_ print: PrintLayers? = nil) -> DesignState {
        let state = DesignFixtures.tray()
        state.sliceSummary?.filaments.append(FilamentUsage(slot: 2, name: "Bambu PLA Basic @BBL P2S", grams: 12, metres: 4, colour: "#000000"))
        state.printFile = PrintFile(file: URL(filePath: "/none/part.gcode.3mf"), name: state.title, summary: state.sliceSummary!)
        state.layers = print.map(LayersReading.ready)
        return state
    }

    static let print = LayerFixtures.box(size: [100, 60, 25], topFrom: 12.65, supportsTo: 9)

    /// A window that shows the layers of the tray up to one of them.
    static func window(_ print: PrintLayers = print, layer: Int? = nil, layout: WindowLayout = WindowLayout(),
                       size: CGSize = WindowLayout.defaultContentSize, dark: Bool = false, metric: Bool = false) async -> TestWindow {
        let state = slicedTray(print)
        if metric { state.units = .metric }
        let window = await TestWindow(state, layout: layout, size: size, dark: dark)
        window.model.showLayers(true)
        if let layer { window.model.show(layer: layer - 1) }
        await window.settle()
        return window
    }

    private func slider(_ window: TestWindow) throws -> LayerNSSlider { try #require(window.views(LayerNSSlider.self).first) }

    private func press(_ key: Int, on slider: LayerNSSlider) throws {
        let text = String(UnicodeScalar(key)!)
        slider.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: 0, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)))
    }

    // MARK: in and out of it

    @Test func theLayersCanBeShownOnceThereIsAPrintFile() async throws {
        let window = await TestWindow(DesignFixtures.tray()), model = window.model
        #expect(!model.isEnabled(.showLayers) && !model.isEnabled(.nextLayer) && !model.isEnabled(.previousLayer))
        model.showLayers(true)
        #expect(!model.showsLayers && window.actions.calls.isEmpty)

        window.state.printFile = Self.slicedTray().printFile
        await window.settle()
        #expect(model.isEnabled(.showLayers) && model.title(.showLayers) == "Show Layers")
        #expect(window.actions.calls.isEmpty, "they are read when they are asked for, and not before")
        #expect(Controls.press("Layers", in: window.window))
        #expect(window.actions.calls == [.readLayers])

        window.state.layers = .reading
        await window.settle()
        #expect(model.showsLayers && model.title(.showLayers) == "Show Object")
        #expect(window.surface?.layers == nil, "the part stays until there is something to show")
        #expect(Controls.words(in: window.window).contains("Reading the layers…"))

        window.state.layers = .ready(Self.print)
        await window.settle()
        #expect(window.surface?.layers?.layer == 124, "all of it at first")
        #expect(Controls.press("Object", in: window.window))
        await window.settle()
        #expect(!model.showsLayers && window.surface?.layers == nil)

        // They are not read a second time, and are as they were left.
        model.perform(.showLayers)
        model.show(layer: 40)
        model.perform(.showLayers)
        model.perform(.showLayers)
        #expect(model.shownLayer == 40 && window.actions.calls == [.readLayers])
    }

    /// The session takes the print file and the layers away as soon as the design changes.
    @Test func theViewGoesBackToTheObjectWhenTheDesignChanges() async throws {
        let window = await Self.window(layer: 30), model = window.model
        #expect(window.surface?.layers != nil)
        window.state.printFile = nil
        window.state.layers = nil
        await window.settle()
        #expect(!model.showsLayers && model.print == nil && window.surface?.layers == nil)
        #expect(window.views(LayerNSSlider.self).isEmpty)

        // The next print is shown whole, once it is asked for.
        window.state.printFile = Self.slicedTray().printFile
        await window.settle()
        #expect(!model.showsLayers)
        model.showLayers(true)
        window.state.layers = .ready(LayerFixtures.box(size: [100, 60, 10]))
        #expect(model.layerTitle == "Layer 50 of 50")
    }

    @Test func anEarlierIterationHasNoLayers() async throws {
        let window = await Self.window()
        window.state.previewing = window.state.iterations[0].id
        await window.settle()
        #expect(!window.model.showsLayers && window.surface?.layers == nil && !window.model.isEnabled(.showLayers))
        #expect(!Controls.all(in: window.window).contains { $0.name == "Layers" })
    }

    @Test func aFailureIsSaidAndCanBeTriedAgain() async throws {
        let window = await TestWindow(Self.slicedTray())
        window.model.showLayers(true)
        window.state.layers = .failed("The sliced file is damaged.")
        await window.settle()
        #expect(Controls.words(in: window.window).contains("The layers could not be shown. The sliced file is damaged."))
        #expect(Controls.press("Try Again", in: window.window))
        #expect(window.actions.calls == [.readLayers, .readLayers])
    }

    /// Beside the standard views there is then room for a symbol and not for two words.
    @Test func aSmallWindowHasOneButtonForBoth() async throws {
        let window = await Self.window(layout: WindowLayout(sidebarShown: true), size: WindowLayout.minimumContentSize)
        #expect(!Controls.all(in: window.window).contains { $0.name == "Object" })
        for isShown in [false, true] {
            #expect(Controls.press("Layers", in: window.window))
            await window.settle()
            #expect(window.model.showsLayers == isShown)
        }
        // The panel with the slider stays between the sidebar and the inspector.
        let part = window.controller.panes.partItem.viewController.view.safeAreaRect, slider = try slider(window)
        let frame = slider.convert(slider.bounds, to: nil)
        #expect(frame.minX > part.minX && frame.maxX < part.maxX)
    }

    // MARK: what it says

    @Test func theLayerItsHeightAndWhatChangesAreSaid() async throws {
        let window = await Self.window(layer: 1), model = window.model
        #expect(model.layerTitle == "Layer 1 of 125" && model.layerChanges == nil)
        model.show(layer: 44)
        #expect(model.layerHeight == "0.354 in" && model.layerChanges == "Supports end here")
        #expect(model.spokenLayer == "Layer 45 of 125, 0.354 inches high. Supports end here")
        model.show(layer: 63)
        #expect(model.layerChanges == "Changes to black")
        window.state.units = .metric
        #expect(model.layerHeight == "12.8 mm")
        model.show(layer: 1000)
        #expect(model.shownLayer == 124)
        model.show(layer: -1)
        #expect(model.shownLayer == 0)
    }

    @Test func aPauseAndALateSupportAreSaid() async throws {
        let one = PrintLayers.Line(from: [1, 1], to: [9, 1], layer: 0, width: 0.4, height: 0.2, kind: .wall, filament: 1)
        var layers = (1...4).map { PrintLayers.Layer(z: Double($0) * 0.2) }
        layers[1].supports = true
        layers[2].supports = true
        layers[2].pause = true
        let window = await Self.window(try PrintLayers(layers: layers, lines: [one], insideEvery: 1, layersEvery: 1)), model = window.model
        model.show(layer: 1)
        #expect(model.layerChanges == "Supports start here")
        model.show(layer: 2)
        #expect(model.layerChanges == "The printer pauses here until you continue · Supports end here")
    }

    @Test func whatIsLeftOutOfALargePrintIsSaid() async throws {
        func note(_ inside: Int, _ layers: Int) async -> String? {
            await Self.window(LayerFixtures.box(size: [20, 20, 5], insideEvery: inside, layersEvery: layers)).model.layerNote
        }
        #expect(await note(1, 1) == nil)
        #expect(await note(2, 1) == "This print is too large to draw in full, so infill and inner walls are shown in every other layer only.")
        #expect(await note(3, 1) == "This print is too large to draw in full, so infill and inner walls are shown in every 3rd layer only.")
        #expect(await note(4, 4) == "This print is too large to draw in full, so only every 4th layer is shown, drawn thicker.")
    }

    // MARK: moving through it

    @Test func theSliderWorksWithTheKeyboardAndVoiceOver() async throws {
        let window = await Self.window(layer: 50), model = window.model, slider = try slider(window)
        #expect(window.window.makeFirstResponder(slider))
        for (key, layer) in [(NSUpArrowFunctionKey, 51), (NSRightArrowFunctionKey, 52), (NSDownArrowFunctionKey, 51), (NSLeftArrowFunctionKey, 50),
                             (NSPageUpFunctionKey, 60), (NSPageDownFunctionKey, 50), (NSHomeFunctionKey, 1), (NSDownArrowFunctionKey, 1),
                             (NSEndFunctionKey, 125), (NSUpArrowFunctionKey, 125)] {
            try press(key, on: slider)
            #expect(model.shownLayer == layer - 1)
        }
        #expect(slider.accessibilityPerformDecrement() && model.shownLayer == 123)
        #expect(slider.accessibilityPerformIncrement() && model.shownLayer == 124)
        #expect(slider.accessibilityLabel() == "Layer")
        model.show(layer: 44)
        await window.settle()
        #expect(slider.integerValue == 44)
        #expect(slider.accessibilityValueDescription() == "Layer 45 of 125, 0.354 inches high. Supports end here")
    }

    @Test func draggingTheSliderShowsTheLayerItIsOn() async throws {
        let window = await Self.window(), slider = try slider(window)
        slider.doubleValue = 61.6
        #expect(slider.sendAction(slider.action, to: slider.target))
        await window.settle()
        #expect(window.model.shownLayer == 62 && window.surface?.layers?.layer == 62)
    }

    @Test func theMenuAndThe3DViewGoLayerByLayerAndSayWhere() async throws {
        let window = await Self.window(layer: 124), model = window.model
        var said: [String] = []
        model.say = { said.append($0) }
        model.perform(.nextLayer)
        #expect(!model.isEnabled(.nextLayer) && model.isEnabled(.previousLayer))
        model.perform(.previousLayer)
        window.surface?.layers?.onStep(-1)
        #expect(said.map { $0.prefix(9) } == ["Layer 125", "Layer 124", "Layer 123"])
        model.show(layer: 0)
        #expect(!model.isEnabled(.previousLayer))
    }

    // MARK: what is in the picture

    @Test func supportsAndThePrimeTowerCanBeLeftOut() async throws {
        let window = await Self.window(layer: 45)
        let words = Controls.words(in: window.window)
        for name in ["Green", "Black", "Show supports", "Show prime tower"] { #expect(words.contains(name)) }
        #expect(Controls.press("Show supports", in: window.window))
        await window.settle()
        #expect(window.surface?.layers?.hidden == [.support])
        #expect(Controls.press("Show supports", in: window.window) && Controls.press("Show prime tower", in: window.window))
        await window.settle()
        #expect(window.surface?.layers?.hidden == [.tower])

        let plain = await Self.window(LayerFixtures.box(size: [40, 40, 10]))
        #expect(!Controls.words(in: plain.window).contains("Show "), "there is nothing to leave out")
    }

    @Test func theLayersAreInTheColoursTheyWereSlicedIn() async throws {
        let window = await Self.window(), model = window.model
        #expect(model.viewportLayers?.colours == [1: "#00AE42", 2: "#000000"])
        window.state.sliceSummary?.filaments = []
        #expect(model.filamentName(2) == "filament 2")
    }

    @Test func facesAndPinsBelongToTheObject() async throws {
        let state = DesignFixtures.trayWithSelection()
        (state.printFile, state.layers) = (Self.slicedTray().printFile, .ready(Self.print))
        let window = await TestWindow(state), model = window.model
        model.togglePlacing()
        #expect(model.pins.placing != nil)
        model.showLayers(true)
        await window.settle()
        #expect(model.pins.placing == nil && !model.canPick)
        for command in [Command.nextFace, .previousFace, .placePins, .pinSelection] { #expect(!model.isEnabled(command), "\(command)") }
        #expect(state.selection != nil, "it is still there when the object is")
        model.showLayers(false)
        #expect(model.canPick && model.isEnabled(.nextFace))
    }

    // MARK: pictures

    enum Scene: String, CaseIterable { case layers, layersAll, layersMetric, layersSmall }

    @Test(arguments: Scene.allCases, [false, true])
    func theLayerViewMatchesItsReference(scene: Scene, dark: Bool) async throws {
        let window = switch scene {
        case .layers: await Self.window(layer: 45, dark: dark)
        case .layersAll: await Self.window(dark: dark)
        // Simplified, and with the most there can be to say about it.
        case .layersMetric: await Self.window(LayerFixtures.box(size: [100, 60, 25], topFrom: 12.65, supportsTo: 9, insideEvery: 3), layer: 64, dark: dark, metric: true)
        case .layersSmall: await Self.window(layer: 64, size: WindowLayout.minimumContentSize, dark: dark)
        }
        try await expectReference("\(scene.rawValue)-\(dark ? "dark" : "light")", settle: window.settle, picture: window.picture)
    }
}
