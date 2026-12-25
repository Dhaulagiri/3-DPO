import Core
import Foundation

/// What Quick Look shows of a saved design, read from the package on disk without opening it: the
/// picture at its fixed path, and the record of the iteration the design is at.
///
/// Nothing here fails. A package that is damaged, or was saved by a newer app, gives less.
public struct PackageGlance: Sendable {
    /// `QuickLook/Preview.png`.
    public var picture: Data?
    /// The same in dark, which only the iteration's own picture has.
    public var darkPicture: Data?
    /// `nil` for a design with no iterations, such as one exported without its history.
    public var iteration: Iteration?

    private struct Info: Decodable { var formatVersion: Int; var head: Iteration.ID? }

    public init(of package: URL) {
        picture = try? Data(contentsOf: package.appending(path: PackageLayout.quickLookPreview))
        guard let info = try? JSONDecoder().decode(Info.self, from: Data(contentsOf: package.appending(path: PackageLayout.info))),
              info.formatVersion <= PackageLayout.formatVersion, let head = info.head,
              let history = try? DesignPackage.readHistory(Data(contentsOf: package.appending(path: PackageLayout.historyIndex)))
        else { return }
        iteration = history.first { $0.id == head }
        // A restore shows the picture of what it brought back.
        var owner = iteration, seen: Set<Iteration.ID> = [head]
        while let next = owner?.restoredFrom, seen.insert(next).inserted, let earlier = history.first(where: { $0.id == next }) { owner = earlier }
        darkPicture = owner.flatMap { try? Data(contentsOf: package.appending(path: PackageLayout.darkPreviewFile(for: $0.id))) }
    }
}

extension DesignPackage {
    static func readHistory(_ index: Data) throws -> [Iteration] { try decoder.decode([Iteration].self, from: index) }
}
