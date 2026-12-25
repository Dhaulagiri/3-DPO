import Core
import CoreGraphics
@testable import DesignDocument
import Foundation

/// The repository's own cable clip, read only.
let clip = try! String(contentsOf: repository.appending(path: "designs/cable-clip/part.py"), encoding: .utf8)

private let repository = (0..<6).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }

/// A completely different file, as when an agent starts over.
let rewrite = """
\"\"\"cable-clip, rewritten as a single extruded profile.\"\"\"
from build123d import *
EXPECT = {"size": (34, 18, 14), "volume": (2200, 3000)}
LENGTH = 34
WIDTH = 18
CABLE_DIAMETER = 7.5
with BuildPart() as model:
    with BuildSketch(Plane.XZ):
        Rectangle(LENGTH, 3)
    extrude(amount=WIDTH)
part = model.part
"""

/// Stands in for the worker's `params` operation, which is what reads parameters in the app.
func parameters(in code: String) -> [String: ParameterValue] {
    let pairs = code.matches(of: /(?m)^([A-Z][A-Z0-9_]*) = (-?[0-9]+(?:\.[0-9]+)?)/).map {
        (String($0.1), ParameterValue.number(Double($0.2)!))
    }
    return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
}

/// Stands in for the worker's `apply` operation.
func setting(_ name: String, to value: Int, in code: String) -> String {
    code.components(separatedBy: "\n").map { $0.hasPrefix("\(name) = ") ? "\(name) = \(value)" : $0 }.joined(separator: "\n")
}

func metrics(_ x: Double, _ volume: Double) -> IterationMetrics {
    IterationMetrics(size: [x, 16, 12.95], volume: volume, triangles: 2368, checks: [Check(name: "size", status: .ok, detail: "")])
}

/// A generated picture, so that no two `shade`s give the same bytes.
func picture(shade: Double = 0.5, width: Int = 1200, height: Int = 900) -> PreviewImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: shade, green: 0.4, blue: 0.2, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return PreviewImage(context.makeImage()!)!
}

extension DesignEditor {
    /// An editor on a new design, with an undo manager of its own.
    convenience init(code: String = "") {
        self.init(package: DesignPackage(code: code), undoManager: UndoManager())
    }

    @discardableResult
    func agentTurn(_ prompt: String, code: String, metrics: IterationMetrics? = nil, preview: PreviewImage? = nil, files: [String: Data] = [:]) -> Iteration {
        package.append(TranscriptItem(.user(text: prompt, selection: nil, attachments: [])), TranscriptItem(.assistant(text: "done")))
        return record(NewIteration(
            kind: .agent, agent: .claude, summary: prompt, code: code, parameters: parameters(in: code),
            metrics: metrics, preview: preview, cachedFiles: files))
    }

    @discardableResult
    func tweak(_ name: String, to value: Int, metrics: IterationMetrics? = nil, preview: PreviewImage? = nil, files: [String: Data] = [:]) -> Iteration {
        let code = setting(name, to: value, in: package.code)
        return record(
            NewIteration(kind: .tweak, summary: "\(name) → \(value)", code: code, parameters: parameters(in: code),
                         metrics: metrics, preview: preview, cachedFiles: files),
            actionName: "Change \(name)")
    }
}

extension DesignPackage {
    /// The conversation in a form short enough to compare.
    var log: [String] {
        transcript.map {
            switch $0.kind {
            case .user(let text, _, _), .assistant(let text), .note(let text), .error(let text): text
            case .iteration(let id): "#\(number(of: id) ?? 0)"
            case .activity(let activity): activity.done
            case .permission(let card): card.summary
            }
        }
    }

    func value(_ name: String) -> Double? { parameters(in: code)[name]?.number }
}
