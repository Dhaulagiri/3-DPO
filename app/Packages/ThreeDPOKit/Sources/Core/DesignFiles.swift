import Foundation

/// A file the user can take out of a design: to share, to export, or to drag to another app.
public enum DesignFile: String, CaseIterable, Sendable {
    /// The design's document, with its history and its conversation.
    case design
    /// The design as it is now, without what led to it.
    case designWithoutHistory
    /// The part's shape as an STL, which every slicer reads.
    case model
    /// The part as a STEP file, which other CAD programs can edit. An imported mesh has none.
    case cadModel
    /// The sliced file, once it has been prepared.
    case printFile

    /// What follows the design's name in the file's.
    public var fileExtension: String {
        switch self {
        case .design, .designWithoutHistory: DocumentType.fileExtension
        case .model: "stl"
        case .cadModel: "step"
        case .printFile: "gcode.3mf"
        }
    }
}

/// Makes the files of one design. The document implements it.
@MainActor
public protocol DesignFiles: AnyObject {
    /// Writes a copy of the file, under the design's name, in a new temporary folder. It belongs
    /// to whoever it is handed to: nothing the app does later changes it.
    func makeFile(_ file: DesignFile) throws -> URL
    /// The same for the print file of one bed of an object in pieces.
    func makePrintFile(ofBed bed: Int) throws -> URL
}

extension DesignState {
    /// Whether there is such a file of the part on screen now.
    public func offers(_ file: DesignFile) -> Bool {
        switch file {
        case .design, .designWithoutHistory: !iterations.isEmpty
        case .model: offersModel
        case .cadModel: offersModel && !isPlainMesh
        case .printFile: printFile != nil && previewing == nil
        }
    }

    /// The model files are the current iteration's, so they are not offered while the window
    /// shows anything else: an earlier part, a value being tried, or a turn's work so far.
    private var offersModel: Bool {
        hasPart && headIteration?.metrics != nil && buildError == nil && pendingValues.isEmpty && previewing == nil && !isTurnRunning
    }
}
