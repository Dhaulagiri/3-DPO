import Core
import Foundation

/// What changed between two iterations, read from their records and code without rebuilding either.
public struct Comparison: Equatable, Sendable {
    public struct ParameterChange: Equatable, Sendable {
        public var name: String
        /// `nil` when the earlier iteration does not have the parameter.
        public var from: ParameterValue?
        /// `nil` when the later iteration does not have the parameter.
        public var to: ParameterValue?

        public init(name: String, from: ParameterValue?, to: ParameterValue?) {
            self.name = name
            self.from = from
            self.to = to
        }
    }

    public var parameters: [ParameterChange]
    public var removedLines: [String]
    public var insertedLines: [String]
    /// Change in millimetres along x, y and z, when both iterations were measured.
    public var sizeDelta: [Double]?
    /// Change in cubic millimetres, when both iterations were measured.
    public var volumeDelta: Double?

    init(from a: Iteration, to b: Iteration, fromCode: String, toCode: String) {
        let names = Set(a.parameters.keys).union(b.parameters.keys).sorted()
        parameters = names.compactMap { name in
            let (from, to) = (a.parameters[name], b.parameters[name])
            return from == to ? nil : ParameterChange(name: name, from: from, to: to)
        }
        let difference = toCode.components(separatedBy: "\n").difference(from: fromCode.components(separatedBy: "\n"))
        removedLines = difference.removals.compactMap { if case .remove(_, let line, _) = $0 { line } else { nil } }
        insertedLines = difference.insertions.compactMap { if case .insert(_, let line, _) = $0 { line } else { nil } }
        if let before = a.metrics, let after = b.metrics {
            if before.size.count == after.size.count {
                sizeDelta = zip(before.size, after.size).map { $1 - $0 }
            }
            if let from = before.volume, let to = after.volume {
                volumeDelta = to - from
            }
        }
    }
}
