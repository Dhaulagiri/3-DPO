import Foundation
import Testing

/// Where a person's API key is taken out of its wrapper. `APIKey` gives it up only through
/// `reveal()`, so these are all the places it can go: its way into the Keychain, and its way to
/// each agent's program. A pasteboard, a log, a document or another child would need one more.
@Suite struct KeyReach {
    @Test func theKeyIsRevealedOnlyWhereItIsStoredAndHandedOver() throws {
        let package = ImportTable.sources, app = package.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(component: "App")
        var places: [String: Int] = [:]
        for folder in [package, app] {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            #expect(!files.isEmpty)
            for file in files {
                let count = try String(contentsOf: file, encoding: .utf8).matches(of: /\.reveal\b/).count
                if count > 0 { places[file.lastPathComponent] = count }
            }
        }
        #expect(places == ["KeychainStore.swift": 1, "LiveAgentLauncher.swift": 1, "CodexWire.swift": 1])
    }
}
