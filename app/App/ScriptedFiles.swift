import Foundation
import TestSupport

/// Makes the files a UI test works with. The program that runs UI tests may read any file and
/// write none, so the app it launches makes them. With `THREEDPO_SCRIPTED`, and this as well:
///
///     THREEDPO_SCRIPTED_FILES   a folder to make, with two generated models in it
///
/// It does nothing in an ordinary launch.
@MainActor
enum ScriptedFiles {
    static func makeIfAsked() {
        guard AppEnvironment.shared.isScripted, let path = ProcessInfo.processInfo.environment["THREEDPO_SCRIPTED_FILES"], !path.isEmpty else { return }
        let folder = URL(filePath: path)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The fake engine tells a part that overhangs by its file's name.
        for name in ["Model", FakeEngine.overhangMarker] {
            try? Data(pyramid.utf8).write(to: folder.appending(component: "\(name).stl"))
        }
    }

    /// A small closed shape. The fake engine makes the same box of any file.
    static let pyramid: String = {
        let (a, b, c, top) = ("0 0 0", "30 0 0", "0 20 0", "0 0 10")
        let facets = [(a, c, b), (a, b, top), (b, c, top), (c, a, top)].map {
            "facet normal 0 0 0\nouter loop\nvertex \($0.0)\nvertex \($0.1)\nvertex \($0.2)\nendloop\nendfacet"
        }
        return (["solid block"] + facets + ["endsolid block"]).joined(separator: "\n") + "\n"
    }()
}
