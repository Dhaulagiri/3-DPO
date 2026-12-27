import Core
import Foundation

public enum DesignPackageError: LocalizedError, Equatable {
    /// The document was saved by a later version of the app. It is refused, not guessed at.
    case newerFormat
    /// A file the document cannot do without is missing or unreadable.
    case damaged(file: String)

    public var errorDescription: String? {
        switch self {
        case .newerFormat: "This design was saved by a newer version of 3-DPO."
        case .damaged(let file): "This design is damaged: “\(file)” is missing or cannot be read."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .newerFormat: "Update 3-DPO to open it."
        case .damaged: "Try an earlier version of the document or a backup."
        }
    }
}

extension DesignPackage {
    private struct FormatVersion: Decodable { var formatVersion: Int; var revision: Int? }
    private struct Info: Codable { var formatVersion: Int; var revision: Int?; var head: Iteration.ID? }

    // MARK: reading

    /// Opens a package. Everything that is source is read here and now, because `FileWrapper`
    /// silently leaves a file out of the next save if it vanished before its first read. Only
    /// `cache/` stays on disk until it is asked for.
    public convenience init(fileWrapper root: FileWrapper) throws {
        /// What this app cannot read of a document a later one saved is not damage, and is not
        /// called it. Until `Info.json` is read the document is taken to be this app's own.
        var revision = PackageLayout.revision
        func unreadable(_ path: String) -> DesignPackageError {
            revision > PackageLayout.revision ? .newerFormat : .damaged(file: path)
        }
        func data(_ path: String) throws -> Data {
            guard let data = root.child(path)?.fileContents else { throw unreadable(path) }
            return data
        }
        /// A folder that is not there is empty. One that cannot be read is an error, because the
        /// next save would write the document without it.
        func files(in path: String) throws -> [String: Data] {
            guard let folder = root.child(path), folder.isDirectory else { return [:] }
            guard let children = folder.fileWrappers else { throw unreadable(path) }
            return try children.filter { $0.value.isRegularFile }.reduce(into: [:]) { found, child in
                guard let data = child.value.regularFileContents else { throw unreadable("\(path)/\(child.key)") }
                found[child.key] = data
            }
        }
        func decode<T: Decodable>(_ type: T.Type, _ data: Data, from path: String) throws -> T {
            do { return try Self.decoder.decode(type, from: data) } catch { throw unreadable(path) }
        }

        let infoData = try data(PackageLayout.info)
        let version = try decode(FormatVersion.self, infoData, from: PackageLayout.info)
        guard version.formatVersion <= PackageLayout.formatVersion else { throw DesignPackageError.newerFormat }
        // The first release wrote none.
        revision = version.revision ?? 1
        let info = try decode(Info.self, infoData, from: PackageLayout.info)

        self.init(code: String(decoding: try data(PackageLayout.code), as: UTF8.self))
        history = try decode([Iteration].self, data(PackageLayout.historyIndex), from: PackageLayout.historyIndex)
        transcript = try data(PackageLayout.conversation).split(separator: UInt8(ascii: "\n")).map {
            try decode(TranscriptItem.self, Data($0), from: PackageLayout.conversation)
        }
        head = info.head
        if let head, iteration(head) == nil { throw unreadable(PackageLayout.historyIndex) }

        for (name, data) in try files(in: PackageLayout.historyCode) where name.hasSuffix(".py") {
            codeByHash[String(name.dropLast(3))] = data
        }
        for (name, data) in try files(in: PackageLayout.historyPreviews) {
            let name = (name as NSString).deletingPathExtension
            if let id = UUID(uuidString: name) {
                previews[id] = data
            } else if name.hasSuffix(PackageLayout.darkSuffix), let id = UUID(uuidString: String(name.dropLast(PackageLayout.darkSuffix.count))) {
                darkPreviews[id] = data
            }
        }
        for (name, folder) in root.child(PackageLayout.cache)?.children ?? [:] {
            if let id = UUID(uuidString: name) { cache[id] = folder.children }
        }
        if root.child(PackageLayout.printer) != nil {
            printerSettings = String(decoding: try data(PackageLayout.printer), as: UTF8.self)
        }
        sourceData = try files(in: PackageLayout.source)
        if let attribution = sourceData.removeValue(forKey: PackageLayout.sourceAttribution.lastPathComponent) {
            sourceAttribution = try decode(SourceAttribution.self, attribution, from: PackageLayout.sourceAttribution)
        }
        // A document from before designs could be printed together has none.
        if root.child(PackageLayout.addedIndex) != nil {
            added = try decode([AddedDesign].self, data(PackageLayout.addedIndex), from: PackageLayout.addedIndex)
            // The document can be someone else's, and what is made of the list relies on this.
            guard Set(added.map(\.id)).count == added.count, added.allSatisfy(\.isPrintable) else {
                throw unreadable(PackageLayout.addedIndex)
            }
            for design in added { addedData[design.id] = try files(in: PackageLayout.added(design.id)) }
        }
        // Nor of this, before an object could be split.
        if root.child(PackageLayout.split) != nil {
            let choice = try decode(SplitChoice.self, data(PackageLayout.split), from: PackageLayout.split)
            guard choice.isPossible else { throw unreadable(PackageLayout.split) }
            split = SplitChoice(cuts: choice.cuts, pegs: choice.pegs)
        }
        tree = root
    }

    // MARK: writing

    /// The package as a file wrapper tree, for the document to write. Files that have not
    /// changed since the last read or save are hard-linked and not written again, provided the
    /// write passes the document's current location as `originalContentsURL` and, after the first
    /// save, used `.withNameUpdating`.
    ///
    /// The result is the live tree, which the next call edits in place, because `FileWrapper`
    /// links unchanged files only when their folders are the very objects it read. Finish writing
    /// it before calling this again.
    public func fileWrapper() throws -> FileWrapper {
        evictCache()
        // Encode first, so that an error leaves the tree as it was.
        let info = try Self.encoder.encode(Info(formatVersion: PackageLayout.formatVersion, revision: PackageLayout.revision, head: head))
        let index = try Self.encoder.encode(history)
        let conversation = try transcript.reduce(into: Data()) { $0 += try Self.lineEncoder.encode($1) + Data("\n".utf8) }
        let attribution = try sourceAttribution.map { try Self.encoder.encode($0) }
        let addedIndex = try added.isEmpty ? nil : Self.encoder.encode(added)
        let cuts = try split.map { try Self.encoder.encode($0) }

        let root = tree ?? FileWrapper(directoryWithFileWrappers: [:])
        // These change under the same name, so they are always written. `FileWrapper` would
        // otherwise link to whatever has that name on disk, even if it was replaced since.
        root.put(info, at: PackageLayout.info)
        root.put(Data(code.utf8), at: PackageLayout.code)
        root.put(conversation, at: PackageLayout.conversation)
        root.put(index, at: PackageLayout.historyIndex)
        root.put(printerSettings.map { Data($0.utf8) }, at: PackageLayout.printer)
        root.put(attribution, at: PackageLayout.sourceAttribution)
        root.put(cuts, at: PackageLayout.split)
        writeQuickLook(to: root)

        // These never change under one name, so what is there already is left to be linked.
        for (hash, data) in codeByHash { root.putIfAbsent(data, at: PackageLayout.codeFile(hash: hash)) }
        for (name, data) in sourceData { root.putIfAbsent(data, at: "\(PackageLayout.source)/\(name)") }
        for (path, data) in previews.map({ (PackageLayout.previewFile(for: $0), $1) }) + darkPreviews.map({ (PackageLayout.darkPreviewFile(for: $0), $1) })
        where root.child(path)?.fileContents != data {
            root.put(data, at: path)
        }
        writeAdded(addedIndex, to: root)
        writeCache(to: root)
        tree = root
        return root
    }

    /// The current design as a separate document, with no iterations, conversation or cached
    /// files: nothing the user typed to the agent. The code, the printer settings, the imported
    /// model with its credit and the picture for Finder stay.
    public func fileWrapperWithoutHistory() throws -> FileWrapper {
        let copy = DesignPackage(code: code, printerSettings: printerSettings)
        copy.sourceAttribution = sourceAttribution
        copy.sourceData = sourceData
        copy.split = split
        copy.added = added
        copy.addedData = addedData.filter { id, _ in added.contains { $0.id == id } }
        let wrapper = try copy.fileWrapper()
        let picture = head == nil ? tree?.child(PackageLayout.quickLookPreview)?.fileContents : headPicture()
        wrapper.put(picture, at: PackageLayout.quickLookPreview)
        return wrapper
    }

    /// Reads the generated files that are still only on disk, for when something else is about to
    /// replace the package there. They stay in memory from then on.
    public func readCache() {
        // A wrapper keeps what it has read.
        for file in cache.values.flatMap(\.values) { _ = file.fileContents }
    }

    /// Forgets the tree on disk, so that the next save writes everything from memory. Needed
    /// once something else has replaced the package.
    func detachFromDisk() {
        cache = cache.mapValues { files in
            files.compactMapValues { $0.fileContents.map(FileWrapper.init(regularFileWithContents:)) }
        }
        tree = nil
    }

    private func headPicture() -> Data? {
        guard let head, let heic = preview(of: head) else { return nil }
        if quickLook?.heic != heic { quickLook = PreviewImage.png(fromStored: heic).map { (heic, $0) } }
        return quickLook?.png
    }

    private func writeQuickLook(to root: FileWrapper) {
        // A document exported without its history has no iteration to take a picture from, and
        // keeps the one it came with.
        if history.isEmpty { return }
        root.put(headPicture(), at: PackageLayout.quickLookPreview)
    }

    /// What is kept of a design never changes under its id, so what is there already is left to be linked.
    private func writeAdded(_ index: Data?, to root: FileWrapper) {
        let folder = (PackageLayout.addedIndex as NSString).deletingLastPathComponent
        guard let index else { return root.remove(folder) }
        root.put(index, at: PackageLayout.addedIndex)
        let names = Set(added.map(\.id.uuidString)).union([PackageLayout.addedIndex.lastPathComponent])
        for name in root.folder(folder).children.keys where !names.contains(name) { root.folder(folder).remove(name) }
        for design in added {
            for (name, data) in addedData[design.id] ?? [:] { root.putIfAbsent(data, at: "\(PackageLayout.added(design.id))/\(name)") }
        }
    }

    private func writeCache(to root: FileWrapper) {
        guard !cache.isEmpty else { return root.remove(PackageLayout.cache) }
        let folder = root.folder(PackageLayout.cache)
        let names = Set(cache.keys.map(\.uuidString))
        for name in folder.children.keys where !names.contains(name) { folder.remove(name) }
        for (id, files) in cache {
            let iteration = folder.folder(id.uuidString)
            for (name, existing) in iteration.children where files[name] !== existing { iteration.remove(name) }
            for (name, file) in files where iteration.children[name] == nil {
                file.preferredFilename = name
                iteration.addFileWrapper(file)
            }
        }
    }

    // MARK: JSON

    // A number that is not finite must not make a document impossible to save.
    private static let notFinite = (positive: "#inf", negative: "#-inf", nan: "#nan")

    private static var lineEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: notFinite.positive, negativeInfinity: notFinite.negative, nan: notFinite.nan)
        return encoder
    }

    private static var encoder: JSONEncoder {
        let encoder = lineEncoder
        encoder.outputFormatting.insert(.prettyPrinted)
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: notFinite.positive, negativeInfinity: notFinite.negative, nan: notFinite.nan)
        return decoder
    }
}

extension String {
    var lastPathComponent: String { (self as NSString).lastPathComponent }
}

/// Paths into a wrapper tree. `FileWrapper` raises an Objective-C exception when a file is asked
/// for its children or a folder for its contents, which a damaged package could provoke.
extension FileWrapper {
    var children: [String: FileWrapper] { isDirectory ? fileWrappers ?? [:] : [:] }
    package var fileContents: Data? { isRegularFile ? regularFileContents : nil }

    package func child(_ path: String) -> FileWrapper? {
        path.split(separator: "/").reduce(self) { $0?.children[String($1)] }
    }

    /// The folder at a path, made if it is not there.
    func folder(_ path: String) -> FileWrapper {
        path.split(separator: "/").map(String.init).reduce(self) { parent, name in
            if let existing = parent.children[name], existing.isDirectory { return existing }
            parent.remove(name)
            let folder = FileWrapper(directoryWithFileWrappers: [:])
            folder.preferredFilename = name
            parent.addFileWrapper(folder)
            return folder
        }
    }

    /// Writes a file at a path, or removes it when there is no data.
    func put(_ data: Data?, at path: String) {
        let parent = (path as NSString).deletingLastPathComponent
        guard let data else {
            child(parent)?.remove(path.lastPathComponent)
            if !parent.isEmpty, let folder = child(parent), folder.children.isEmpty { remove(parent) }
            return
        }
        let folder = folder(parent)
        folder.remove(path.lastPathComponent)
        folder.addRegularFile(withContents: data, preferredFilename: path.lastPathComponent)
    }

    func putIfAbsent(_ data: Data, at path: String) {
        if child(path) == nil { put(data, at: path) }
    }

    /// Removes a direct child.
    func remove(_ name: String) {
        if let existing = children[name] { removeFileWrapper(existing) }
    }
}
