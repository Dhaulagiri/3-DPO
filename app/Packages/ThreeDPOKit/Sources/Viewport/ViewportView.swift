import AppKit
import Core
import SwiftUI

/// The 3D view of one part, on its bed grid.
///
/// The view owns the camera and nothing else. The caller owns the selection: a click is reported
/// through `onPick`, and the face is coloured once the caller passes it back as `highlight`.
/// Replacing the mesh keeps the camera, unless the new one is `shownWhole`; the first mesh after
/// none is fitted to the view, and seen from the front if its design marks one.
public struct ViewportView<MenuContent: View>: View {
    private let mesh: ViewportMesh?
    private let shownWhole: ViewportMesh?
    private let copies: [SIMD2<Float>]
    private let others: [StandingMesh]
    private let highlight: Int?
    private let bodyColours: [String?]?
    private let hasSelection: Bool
    private let appearance: ViewportAppearance?
    private let style: ViewportLook
    private let gridSpacing: Double
    private let obscured: EdgeInsets
    private let controller: ViewportController
    private let layers: ViewportLayers?
    private let summary: String
    private let marks: [String]
    private let pins: ViewportPins
    private let clipboard: ViewportClipboard
    private let faceName: (ViewportMesh.Face) -> String
    private let onPick: (FacePick?) -> Void
    private let menu: ((FacePick?) -> MenuContent)?
    @Environment(\.colorScheme) private var colorScheme
    /// The mesh is one the graphics processor has no room for.
    @State private var cannotDraw = false

    /// - Parameters:
    ///   - shownWhole: A mesh that is fitted to the view when it replaces another, such as a
    ///     model that has just been imported.
    ///   - copies: How far each copy of the part stands from it on the bed, in millimetres. They are
    ///     drawn as the part is, and a click on one is a click on the part.
    ///   - others: Other designs that are printed on the same bed, where they stand. They are drawn
    ///     in their own colours, and a click on one is a click on nothing.
    ///   - highlight: The index of the face to colour, in this mesh. Face 0 of a plain mesh is
    ///     the whole body.
    ///   - bodyColours: The filament colours of the mesh's bodies, `#RRGGBB`, where they have been
    ///     changed since the mesh was made. `nil` has each as the mesh says.
    ///   - hasSelection: Whether there is a selection for Escape to clear even without a
    ///     `highlight`: a point on a plain mesh, or a face that has gone from the part.
    ///   - appearance: Light or dark; `nil` follows the window.
    ///   - style: What the view looks like.
    ///   - gridSpacing: The side of one square of the bed grid, in millimetres.
    ///   - obscured: Margins of the view that a toolbar or an inspector covers. The part is
    ///     centred in the rest.
    ///   - layers: The sliced print up to a layer, which is shown in place of the part.
    ///   - summary: What VoiceOver says of the part as a whole.
    ///   - marks: The part's width, depth and height in words, which are written beside it.
    ///   - pins: The pins on the part, and what is done with them.
    ///   - clipboard: What Copy and Paste do while the view has the keyboard.
    ///   - faceName: What VoiceOver calls a face.
    ///   - onPick: A click on a face, or `nil` for a click beside the part. Also called for faces
    ///     chosen from the keyboard, the controller or VoiceOver.
    ///   - menu: The context menu for the face under the pointer, or for `nil` beside the part.
    ///     It does not change the selection. Return nothing to show no menu.
    public init(
        mesh: ViewportMesh?, shownWhole: ViewportMesh? = nil, copies: [SIMD2<Float>] = [], others: [StandingMesh] = [], highlight: Int? = nil, bodyColours: [String?]? = nil, hasSelection: Bool = false, appearance: ViewportAppearance? = nil, style: ViewportLook = .standard,
        gridSpacing: Double = 10, obscured: EdgeInsets = EdgeInsets(), controller: ViewportController,
        layers: ViewportLayers? = nil, summary: String = "", marks: [String] = [], pins: ViewportPins = ViewportPins(), clipboard: ViewportClipboard = ViewportClipboard(), faceName: @escaping (ViewportMesh.Face) -> String, onPick: @escaping (FacePick?) -> Void,
        @ViewBuilder menu: @escaping (FacePick?) -> MenuContent
    ) {
        self.init(mesh: mesh, shownWhole: shownWhole, copies: copies, others: others, highlight: highlight, bodyColours: bodyColours, hasSelection: hasSelection, appearance: appearance, style: style, gridSpacing: gridSpacing,
                  obscured: obscured, controller: controller, layers: layers, summary: summary, marks: marks, pins: pins, clipboard: clipboard, faceName: faceName, onPick: onPick, optionalMenu: menu)
    }

    private init(
        mesh: ViewportMesh?, shownWhole: ViewportMesh?, copies: [SIMD2<Float>], others: [StandingMesh], highlight: Int?, bodyColours: [String?]?, hasSelection: Bool, appearance: ViewportAppearance?, style: ViewportLook, gridSpacing: Double,
        obscured: EdgeInsets, controller: ViewportController, layers: ViewportLayers?, summary: String, marks: [String], pins: ViewportPins, clipboard: ViewportClipboard, faceName: @escaping (ViewportMesh.Face) -> String,
        onPick: @escaping (FacePick?) -> Void, optionalMenu: ((FacePick?) -> MenuContent)?
    ) {
        self.mesh = mesh
        self.shownWhole = shownWhole
        self.copies = copies
        self.others = others
        self.highlight = highlight
        self.bodyColours = bodyColours
        self.hasSelection = hasSelection
        self.appearance = appearance
        self.style = style
        self.gridSpacing = gridSpacing
        self.obscured = obscured
        self.controller = controller
        self.layers = layers
        self.summary = summary
        self.marks = marks
        self.pins = pins
        self.clipboard = clipboard
        self.faceName = faceName
        self.onPick = onPick
        menu = optionalMenu
    }

    public var body: some View {
        switch SceneRenderer.shared {
        case .success(let renderer):
            Representable(renderer: renderer, view: self, look: appearance ?? ViewportAppearance(colorScheme), cannotDraw: $cannotDraw)
                .overlay {
                    if cannotDraw {
                        ContentUnavailableView("This Model Is Too Large to Draw", systemImage: "cube.transparent",
                                               description: Text("It has more detail than this Mac’s graphics processor has room for. It can still be sliced and printed."))
                    }
                }
        case .failure:
            ContentUnavailableView("The 3D view needs a graphics processor", systemImage: "cube.transparent")
        }
    }

    private struct Representable: NSViewRepresentable {
        let renderer: SceneRenderer
        let view: ViewportView
        let look: ViewportAppearance
        @Binding var cannotDraw: Bool

        func makeNSView(context: Context) -> ViewportSurface { ViewportSurface(renderer: renderer) }

        func updateNSView(_ surface: ViewportSurface, context: Context) {
            view.controller.surface = surface
            surface.look = look
            surface.style = view.style
            surface.isHighContrast = context.environment.colorSchemeContrast == .increased
            let isLeftToRight = context.environment.layoutDirection == .leftToRight
            surface.obscured = NSEdgeInsets(
                top: view.obscured.top, left: isLeftToRight ? view.obscured.leading : view.obscured.trailing,
                bottom: view.obscured.bottom, right: isLeftToRight ? view.obscured.trailing : view.obscured.leading)
            surface.onPick = view.onPick
            surface.summary = view.summary
            surface.markLabels = view.marks
            surface.faceName = view.faceName
            surface.contextMenu = { [menu = view.menu] pick in
                guard let menu else { return nil }
                let hosting = NSHostingMenu(rootView: menu(pick))
                hosting.update()
                return hosting.items.isEmpty ? nil : hosting
            }
            surface.highlight = view.highlight
            surface.bodyColours = view.bodyColours
            surface.hasSelection = view.hasSelection
            surface.pins = view.pins
            surface.clipboard = view.clipboard
            surface.gridSpacing = view.gridSpacing
            surface.copies = view.copies
            surface.others = view.others
            surface.layers = view.layers
            // Comparing meshes is cheap: the same mesh shares its bytes, and another one almost
            // always differs in length or in its header.
            if (surface.mesh ?? surface.undrawn) != view.mesh {
                surface.take(view.mesh, fits: view.mesh != nil && view.mesh == view.shownWhole)
            }
            // Not while the view is being updated, which is now.
            let isUndrawn = surface.undrawn != nil
            if isUndrawn != cannotDraw { Task { @MainActor in cannotDraw = isUndrawn } }
        }
    }
}

public extension ViewportView where MenuContent == EmptyView {
    /// A view without a context menu.
    init(
        mesh: ViewportMesh?, shownWhole: ViewportMesh? = nil, copies: [SIMD2<Float>] = [], others: [StandingMesh] = [], highlight: Int? = nil, bodyColours: [String?]? = nil, hasSelection: Bool = false, appearance: ViewportAppearance? = nil, style: ViewportLook = .standard,
        gridSpacing: Double = 10, obscured: EdgeInsets = EdgeInsets(), controller: ViewportController,
        summary: String = "", marks: [String] = [], faceName: @escaping (ViewportMesh.Face) -> String, onPick: @escaping (FacePick?) -> Void
    ) {
        self.init(mesh: mesh, shownWhole: shownWhole, copies: copies, others: others, highlight: highlight, bodyColours: bodyColours, hasSelection: hasSelection, appearance: appearance, style: style, gridSpacing: gridSpacing,
                  obscured: obscured, controller: controller, layers: nil, summary: summary, marks: marks, pins: ViewportPins(), clipboard: ViewportClipboard(), faceName: faceName, onPick: onPick, optionalMenu: nil)
    }
}
