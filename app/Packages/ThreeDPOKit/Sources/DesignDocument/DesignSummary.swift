import Core
import Foundation

/// What a saved design is, in a few facts, for places that show designs without opening them:
/// Spotlight and Shortcuts.
public struct DesignSummary: Sendable {
    public var title: String
    /// What it was started from: the first prompt, or the name of the imported file.
    public var about: String?
    /// The part's overall size in millimetres: x, y, z. `nil` before there is one.
    public var size: [Double]?
    /// What printing it takes. `nil` if it has not been sliced as it is now.
    public var print: SliceSummary?
    public var iterations: Int
    /// When the design last changed, as its history has it.
    public var changed: Date?
    /// A small picture of the part, as HEIC.
    public var picture: Data?
    /// Made from a model someone may have rights in.
    public var isFromImportedModel: Bool

    public init(_ package: DesignPackage, title: String) {
        let head = package.head.flatMap(package.iteration)
        self.title = title
        about = package.history.first?.summary
        size = head?.metrics?.size
        print = head?.metrics?.slice
        iterations = package.history.count
        changed = package.history.last?.date
        picture = head.flatMap { package.preview(of: $0.id) }
        isFromImportedModel = package.sourceAttribution != nil
    }

    /// Reads a design's file. It changes nothing in it.
    public init(contentsOf file: URL) throws {
        self.init(try DesignPackage(contentsOf: file), title: file.deletingPathExtension().lastPathComponent)
    }

    /// "3.94 × 2.36 × 0.98 in · 49 min · 36.2 g · 39.1 ft"
    public func line(in units: DisplayUnits, locale: Locale = .current) -> String {
        guard let size else { return "No part yet" }
        return [units.sizeText(millimetres: size, locale: locale), print?.figures(in: units, locale: locale)].compactMap { $0 }.joined(separator: " · ")
    }
}

extension DesignPackage {
    public convenience init(contentsOf file: URL) throws {
        // Through a new `URL`: one that was used before may remember the file it saw.
        try self.init(fileWrapper: FileWrapper(url: URL(filePath: file.path(percentEncoded: false))))
    }

    /// The current part as one of its model files. `nil` if there is none: an imported model has
    /// no STEP, and a part that did not build has neither.
    public func modelFile(_ file: DesignFile) -> Data? {
        let name: String? = switch file {
        case .model: PackageLayout.Cached.stl
        case .cadModel: PackageLayout.Cached.step
        case .design, .designWithoutHistory, .printFile: nil
        }
        return name.flatMap { name in head.flatMap { cachedFile(name, of: $0) } }
    }
}
