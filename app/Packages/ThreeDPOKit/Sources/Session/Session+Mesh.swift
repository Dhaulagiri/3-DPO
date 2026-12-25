import Core
import DesignDocument
import Foundation

// Measuring and changing an imported model. The engine writes each change into the design's code
// as a step of its own, so it is built, recorded and undone like any other.

extension Session {
    /// A change the user asked for with the app's own controls. It becomes one iteration.
    public func changeModel(_ operation: MeshOperation) {
        guard !state.parametersLocked, state.isPlainMesh else { return }
        commitTweakNow()
        work.add { [self] ticket in await change(operation, ticket) }
    }

    private func change(_ operation: MeshOperation, _ ticket: SerialWork.Ticket) async {
        guard let engine, ticket.isCurrent, let codeBefore = folder.code() else { return }
        state.activity = Activity(.building, operation == .measure ? "Measuring…" : "Changing the model…")
        let result: MeshOperationResult
        do {
            result = try await engine.meshOperation(operation)
        } catch {
            try? folder.write(code: codeBefore)
            if !(error is CancellationError) { fail(error.localizedDescription, status: "The model was not changed") }
            return
        }
        if let measurement = result.measurement { state.measurement = measurement }
        guard result.changedDesign else {
            if operation != .measure { log(.note(result.summary)) }
            return rest()
        }
        // A value that did not build was never written, and the code has just changed.
        state.pendingValues = [:]
        state.failedValue = nil
        guard case .built = await build(renderPreview: false, showingWhole: operation.reshapes) else {
            // The code goes back to what was last recorded, and so does the part.
            let reason = state.buildError
            try? folder.write(code: codeBefore)
            await build(renderPreview: false)
            return fail("The changed model did not build, so it is as it was before. \(reason ?? "")", status: "The model was not changed")
        }
        let summary = state.units.text(fromToolkit: result.summary)
        guard await recordIteration(kind: .tweak, summary: summary, actionName: Words.action(operation), ticket: ticket) else { return }
        tellAgent("The user changed the model with the app’s controls: \(result.summary) The code has the change.")
        startSlice()
    }

    // MARK: the agent's tools

    /// The same operations, asked for by the agent. What it changes becomes part of its turn's
    /// one iteration. The reply is the agent's to read, so it is in millimetres.
    func changeModelForAgent(_ tool: String, _ arguments: JSONValue) async -> ToolResult {
        guard let operation = Self.operation(tool, arguments) else {
            return ToolResult(isError: true, text: "The arguments are not what \(tool) takes. Lengths are plain numbers in millimetres.")
        }
        await prepare()
        guard let engine else { return ToolResult(isError: true, text: "The design is not ready yet.") }
        do {
            let result = try await engine.meshOperation(operation)
            if let measurement = result.measurement { return ToolResult(text: AgentText.measured(measurement)) }
            guard result.changedDesign else { return ToolResult(text: result.summary) }
            let build = await buildForAgent(slicing: false)
            return ToolResult(isError: build.isError, text: "\(result.summary) part.py has the change: read it again before you edit it.\n\(build.text)")
        } catch {
            return ToolResult(isError: true, text: error.localizedDescription)
        }
    }

    private static func operation(_ tool: String, _ arguments: JSONValue) -> MeshOperation? {
        /// An optional argument's number, and whether something else was given in its place.
        func number(_ name: String) -> (value: Double?, isWrong: Bool) {
            guard let given = arguments[name], given != .null else { return (nil, false) }
            return (given.doubleValue, given.doubleValue == nil)
        }
        switch tool {
        case AgentTools.measure.name:
            return .measure
        case AgentTools.scale.name:
            switch (arguments["factor"]?.doubleValue, arguments["longest_mm"]?.doubleValue) {
            case (let factor?, nil): return .scale(.factor(factor))
            case (nil, let length?): return .scale(.longestSide(length))
            default: return nil
            }
        case AgentTools.addBase.name:
            let margin = number("margin_mm")
            guard let thickness = number("thickness_mm").value, !margin.isWrong else { return nil }
            return .addBase(thickness: thickness, margin: margin.value ?? 0)
        case AgentTools.fitTo.name:
            let clearance = number("clearance_mm")
            guard let opening = arguments["opening"]?.intValue, !clearance.isWrong else { return nil }
            return .fitTo(opening: opening, clearance: clearance.value ?? 0.3)
        default:
            return nil
        }
    }
}

private extension MeshOperation {
    /// Whether the part comes out of it a size or shape the camera is not set for.
    var reshapes: Bool {
        switch self {
        case .scale, .fitTo: true
        case .measure, .addBase: false
        }
    }
}
