import AppIntents
import AppKit
import Core
import CoreSpotlight
import DesignDocument
import UniformTypeIdentifiers

/// A saved design as Shortcuts, Siri and Spotlight know it. It is named by its file, so there is
/// no list of designs to keep: whatever file the user picks is one.
///
/// Its facts are read from the file and stay on this Mac.
struct DesignEntity: FileEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Design", numericFormat: "\(placeholder: .int) designs")
    /// `DocumentType.typeIdentifier`, spelled out: the build reads this line without running it.
    static let supportedContentTypes = [UTType(exportedAs: "io.github.dhaulagiri.3dpo.design")]
    static let defaultQuery = DesignQuery()

    let id: FileEntityIdentifier

    @Property(title: "Name") var name: String
    @Property(title: "Size") var size: String
    @Property(title: "Print Time") var printTime: Measurement<UnitDuration>?
    @Property(title: "Filament Weight") var filament: Measurement<UnitMass>?
    @Property(title: "Iterations") var iterations: Int

    private let summary: DesignSummary
    private let line: String

    init(_ file: URL) throws { try self.init(file, summary: DesignSummary(contentsOf: file)) }

    init(_ file: URL, summary: DesignSummary) throws {
        id = try .file(url: file)
        self.summary = summary
        let units = DisplayUnits.saved()
        line = summary.line(in: units)
        name = summary.title
        size = summary.size.map { units.sizeText(millimetres: $0) } ?? ""
        printTime = summary.print.map { Measurement(value: ($0.seconds / 60).rounded(), unit: .minutes) }
        filament = summary.print.map { Measurement(value: $0.grams, unit: .grams) }
        iterations = summary.iterations
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(summary.title)", subtitle: "\(line)", image: summary.picture.map { .init(data: $0) } ?? .init(systemName: "cube"))
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = summary.title
        attributes.title = summary.title
        attributes.contentDescription = [summary.about, line].compactMap { $0 }.joined(separator: "\n")
        attributes.keywords = ["3D print", "3-DPO"]
        attributes.thumbnailData = summary.picture
        attributes.contentModificationDate = summary.changed
        return attributes
    }

    /// The design's file, if it is still there.
    static func file(of id: FileEntityIdentifier) async throws -> URL {
        guard let file = try await id.fileURL, FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            throw DesignIntentError.fileIsGone
        }
        return file
    }
}

/// Finds designs among the ones opened lately. Any other can be chosen as a file.
struct DesignQuery: EntityStringQuery, IndexedEntityQuery {
    func entities(for identifiers: [DesignEntity.ID]) async throws -> [DesignEntity] {
        var found: [DesignEntity] = []
        for id in identifiers {
            // A design that was deleted, or cannot be read, is left out.
            if let file = try? await DesignEntity.file(of: id), let design = try? DesignEntity(file) { found.append(design) }
        }
        return found
    }

    func entities(matching string: String) async throws -> [DesignEntity] {
        try await suggestedEntities().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [DesignEntity] {
        await Self.recentFiles().compactMap { try? DesignEntity($0) }
    }

    @MainActor static func recentFiles() -> [URL] {
        // Those of a scripted launch are nobody's designs.
        AppEnvironment.isOrdinary ? NSDocumentController.shared.recentDocumentURLs : []
    }

    // MARK: Spotlight asking for its entries again. The app has the one index, the default one.

    func reindexEntities(for identifiers: [DesignEntity.ID], indexDescription: CSSearchableIndexDescription) async throws {
        try await CSSearchableIndex.default().indexAppEntities(entities(for: identifiers))
    }

    func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
        try await CSSearchableIndex.default().indexAppEntities(suggestedEntities())
    }
}
