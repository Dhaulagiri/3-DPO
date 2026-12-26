import Core
import Foundation

// Pictures the user attaches, and the outlines traced from them. A design reads an outline file
// beside its code, so the document keeps each one like an imported model's files, and rebuilds
// any iteration without the picture.

extension Session {
    /// The agent's trace tool. The reply is the agent's to read, so it is in millimetres.
    func traceForAgent(_ arguments: JSONValue) async -> ToolResult {
        guard let request = Self.traceRequest(arguments) else {
            return ToolResult(isError: true, text: "3dpo_trace takes a picture, its path in the working folder, and either width_mm or height_mm as a plain number of millimeters.")
        }
        await prepare()
        guard let engine else { return ToolResult(isError: true, text: "The design is not ready yet.") }
        do {
            let result = try await engine.trace(request)
            return ToolResult(text: "\(result.summary)\nWrote \(result.file) beside part.py. Read it there with `outlines.load(\"\(result.file)\")` "
                + "after `from threedpo import outlines`, as PICTURE-GUIDE.md shows.")
        } catch {
            return ToolResult(isError: true, text: Words.shortened(error.localizedDescription))
        }
    }

    private static func traceRequest(_ arguments: JSONValue) -> TraceRequest? {
        func given(_ name: String) -> JSONValue? { arguments[name].flatMap { $0 == .null ? nil : $0 } }
        guard let picture = given("picture")?.stringValue, !picture.isEmpty else { return nil }
        let size: TraceRequest.Size
        switch (given("width_mm"), given("height_mm")) {
        case (let width?, nil): guard let mm = width.doubleValue, mm > 0 else { return nil }; size = .width(mm)
        case (nil, let height?): guard let mm = height.doubleValue, mm > 0 else { return nil }; size = .height(mm)
        default: return nil
        }
        var request = TraceRequest(picture: picture, size: size)
        if let threshold = given("threshold") {
            guard let level = threshold.doubleValue else { return nil }
            request.threshold = level
        }
        if let invert = given("invert") {
            guard case .bool(let flag) = invert else { return nil }
            request.invert = flag
        }
        if let transparency = given("transparency") {
            guard let choice = transparency.stringValue.flatMap(TraceRequest.Transparency.init) else { return nil }
            request.transparency = choice
        }
        return request
    }

    /// Puts each outline file the turn left beside the code into the document, for the job the
    /// ticket is of. A name the document already has keeps what it has: an earlier iteration may
    /// read it, and the toolkit gives a new outline a new name.
    func keepOutlines(ticket: SerialWork.Ticket) {
        guard ticket.isCurrent else { return }
        for (name, data) in outlinesInFolder() where package.sourceFile(name) == nil { package.setSourceFile(data, named: name) }
    }

    /// The outline files beside the code, those the document does not have yet included.
    func outlinesInFolder() -> [(name: String, data: Data)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.design.folder.path)) ?? []
        return names.sorted().filter { $0.hasSuffix(TraceResult.fileSuffix) }.compactMap { name in
            Self.outline(at: folder.design.folder.appending(component: name)).map { (name, $0) }
        }
    }

    /// The file's contents if it is a plain file that reads as an outline. The agent can put
    /// anything in the folder, and what is kept goes wherever the document goes.
    private static func outline(at file: URL) -> Data? {
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink == false, (values?.fileSize ?? .max) <= largestOutline,
              let data = try? Data(contentsOf: file),
              let outline = try? JSONDecoder().decode(OutlineFile.self, from: data), outline.format == 1 else { return nil }
        return data
    }

    private static let largestOutline = 20_000_000

    private struct OutlineFile: Decodable {
        var format: Int
        var shapes: [JSONValue]
    }
}

/// A file attached to a prompt, where the agent finds it. Paths are relative to the working folder.
struct AttachedFile: Equatable {
    var path: String
    /// The SVG that `path` is a picture of, or `path` itself if the system could not draw it.
    var drawing: String?

    static func isDrawing(_ file: URL) -> Bool { file.pathExtension.lowercased() == "svg" }
}

/// What the agent is told about the files attached to a prompt.
enum Attachments {
    /// What the toolkit can trace, and what both agents can look at.
    static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp"]

    static func isPicture(_ path: String) -> Bool {
        pictureExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    static func text(_ files: [AttachedFile], for agent: AgentKind) -> String? {
        let pictures = files.map(\.path).filter(isPicture), others = files.map(\.path).filter { !isPicture($0) }
        var parts: [String] = []
        if !pictures.isEmpty {
            let viewer = agent == .claude ? "Read" : "view_image"
            parts.append("Attached \(pictures.count == 1 ? "picture" : "pictures"): \(pictures.joined(separator: ", ")). "
                + "Look at \(pictures.count == 1 ? "it" : "each") with \(viewer), then read PICTURE-GUIDE.md here: "
                + "trace a logo or drawing with 3dpo_trace, never redraw it by eye.")
        }
        for file in files {
            guard let drawing = file.drawing, drawing != file.path else { continue }
            parts.append("\(file.path) shows the drawing \(drawing). Give 3dpo_trace the drawing, whose own outlines are exact, "
                + "and the picture only if it refuses the drawing.")
        }
        if !others.isEmpty {
            let reader = agent == .claude ? "which you can open with Read" : "which you can read in the shell"
            parts.append("Attached files, \(reader): \(others.joined(separator: ", "))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}
