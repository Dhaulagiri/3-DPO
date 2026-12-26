import Foundation
import Testing

/// The import table from docs/architecture.md. The package manifest declares the
/// same dependencies, but a manifest alone does not stop a file importing a module that happens
/// to have been built already, so this reads every source file and checks its imports.
@Suite struct ImportTable {
    static let allowed: [String: Set<String>] = [
        "Core": [],
        "DesignDocument": ["Core"],
        "AgentKit": ["Core"],
        "EngineBridge": ["Core"],
        "Viewport": ["Core"],
        "MeshImport": ["Core"],
        "BambuCloud": ["Core"],
        "ToolRelay": ["Core"],
        "ToolRelayCLI": ["ToolRelay"],
        "Session": ["Core", "DesignDocument", "AgentKit", "EngineBridge", "MeshImport"],
        "AppUI": ["Core", "Viewport"],
        "TestSupport": ["Core", "AgentKit", "EngineBridge"],
    ]

    static let sources = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(component: "Sources")

    @Test func everyModuleIsInTheTable() throws {
        let folders = try FileManager.default.contentsOfDirectory(at: Self.sources, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
        #expect(Set(folders) == Set(Self.allowed.keys))
    }

    @Test(arguments: allowed.keys.sorted())
    func moduleImportsOnlyWhatItMay(module: String) throws {
        let modules = Set(Self.allowed.keys)
        let may = Self.allowed[module]!
        let folder = Self.sources.appending(component: module)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty, "\(module) has no Swift files")
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /(?m)^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:public\s+|internal\s+|package\s+|private\s+|fileprivate\s+)?import\s+(?:(?:struct|class|enum|protocol|typealias|func|var|let)\s+)?(\w+)/) {
                let imported = String(match.1)
                guard modules.contains(imported) else { continue }
                #expect(may.contains(imported), "\(module)/\(file.lastPathComponent) imports \(imported), which the import table does not allow")
            }
        }
    }
}
