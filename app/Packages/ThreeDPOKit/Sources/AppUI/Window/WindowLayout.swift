import CoreGraphics

/// How one document's window is arranged. The window reports every change through
/// `DesignWindowController.onLayoutChange`; the document stores the value and hands it back when
/// it opens the window again. A new document starts from the defaults: sidebar hidden
/// until the design has a second iteration.
public struct WindowLayout: Codable, Equatable, Sendable {
    public var sidebarShown: Bool
    public var inspectorShown: Bool
    public var inspectorWidth: Double
    public var segment: InspectorSegment
    /// The Design segment's sections the user has opened or folded. `nil` in a layout saved without them.
    public var openSections: [String: Bool]?

    public init(
        sidebarShown: Bool = false, inspectorShown: Bool = true,
        inspectorWidth: Double = Self.defaultInspectorWidth, segment: InspectorSegment = .conversation,
        openSections: [String: Bool]? = nil
    ) {
        self.sidebarShown = sidebarShown
        self.inspectorShown = inspectorShown
        self.inspectorWidth = inspectorWidth
        self.segment = segment
        self.openSections = openSections
    }

    public static let defaultInspectorWidth: Double = 350
    static let inspectorWidths: ClosedRange<Double> = 300...520
    static let sidebarWidths: ClosedRange<Double> = 220...340
    static let minimumPartWidth: CGFloat = 320
    static let minimumContentSize = CGSize(width: 880, height: 560)
    public static let defaultContentSize = CGSize(width: 1280, height: 800)
}

/// The two halves of the inspector.
public enum InspectorSegment: String, Codable, Sendable, CaseIterable, Identifiable {
    case conversation, design
    public var id: String { rawValue }
    var title: String { self == .conversation ? "Conversation" : "Design" }
}
