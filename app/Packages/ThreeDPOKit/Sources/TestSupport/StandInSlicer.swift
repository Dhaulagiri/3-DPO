import EngineBridge
import Foundation

/// An app folder for the toolkit to slice with in place of Bambu Studio: the installed app's
/// presets, and `tests/stand_in_slicer.py` as the program. The real program is slow, and puts an icon
/// in the Dock if the toolkit gets it wrong, so a test starts it only for what it alone can prove.
public struct StandInSlicer {
    private let folder: URL
    /// What to give `EngineConfiguration.bambuStudio`.
    public let app: URL

    /// `toolkit` is the repository. `configuration` says where Python and the installed app are.
    public init(toolkit: URL, configuration: EngineConfiguration) throws {
        folder = try Fixtures.temporaryFolder("stand-in-slicer")
        app = folder.appending(component: "Quiet.app")
        let contents = app.appending(component: "Contents")
        let program = contents.appending(path: "MacOS/BambuStudio")
        let files = FileManager.default
        try files.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(
            at: contents.appending(component: "Resources"),
            withDestinationURL: configuration.bambuStudio.appending(path: "Contents/Resources"))
        let info = [
            "CFBundleExecutable": "BambuStudio", "CFBundleIdentifier": "local.test.stand-in-slicer",
            "CFBundleShortVersionString": "02.09.02.62",
        ]
        try PropertyListEncoder().encode(info).write(to: contents.appending(component: "Info.plist"))
        let script = try String(contentsOf: toolkit.appending(path: "tests/stand_in_slicer.py"), encoding: .utf8)
        try "#!\(configuration.locate(.python).path) -I\n\(script)".write(to: program, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    public func remove() { try? FileManager.default.removeItem(at: folder) }
}
