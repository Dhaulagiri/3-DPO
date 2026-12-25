import AppIntents
import AppKit
import CoreSpotlight
import DesignDocument

/// Keeps Spotlight's entries for designs up to date: one for each design that has been saved or
/// opened in an ordinary launch. A scripted launch, a rehearsal and an acceptance run add nothing.
@MainActor
enum DesignIndex {
    /// The designs that have an entry, so that those of deleted files can be taken away again.
    private static let key = "designsInSpotlight"

    private static var listed: Set<FileEntityIdentifier> {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Set<FileEntityIdentifier>.self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func add(_ file: URL, _ summary: DesignSummary) {
        guard AppEnvironment.isOrdinary, CSSearchableIndex.isIndexingAvailable() else { return }
        Task {
            // Spotlight is a convenience: a design is saved whether or not it can be listed there.
            guard let design = try? DesignEntity(file, summary: summary) else { return }
            try? await CSSearchableIndex.default().indexAppEntities([design])
            listed.insert(design.id)
        }
    }

    /// Takes away the entries of designs whose files are gone.
    static func tidy() {
        guard AppEnvironment.isOrdinary, CSSearchableIndex.isIndexingAvailable() else { return }
        Task {
            var gone: [FileEntityIdentifier] = []
            for id in listed where (try? await DesignEntity.file(of: id)) == nil { gone.append(id) }
            guard !gone.isEmpty else { return }
            try? await CSSearchableIndex.default().deleteAppEntities(identifiedBy: gone, ofType: DesignEntity.self)
            listed.subtract(gone)
        }
    }
}
