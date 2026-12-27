import Core

// The app slices after every change, and takes the print file and the pieces back while it does. What
// the Design segment shows of them keeps its place meanwhile, so that nothing below it moves.

extension WindowModel {
    /// The part on screen is to be sliced and nothing known stands in the way, so a print file is
    /// on its way or there already.
    private var canBeSliced: Bool {
        guard state.previewing == nil, state.hasPart, state.buildError == nil, state.copiesThatFit == nil, state.bedProblem == nil, state.splitProblem == nil,
              !state.checksFailed || state.split != nil && state.checks.failOnlyOnSize else { return false }
        return switch state.activity.phase {
        // A value that does not build leaves the part as it was.
        case .failed: state.failedValue != nil
        // Outside a turn it is the user who has to say how it is printed.
        case .waitingForUser: state.isTurnRunning
        case .idle: !state.sliceIsCurrent
        case .agentWorking, .rebuilding, .building, .slicing: true
        }
    }

    /// There is no print file, or not one for every bed, and there will be without the user doing anything.
    var awaitsSlice: Bool { canBeSliced && (state.split == nil ? state.printFile == nil : !state.sliceIsCurrent) }

    /// The pieces, or the last ones while they are being made again.
    var piecesInPlace: SplitLayout? { state.splitLayout ?? (state.split != nil && canBeSliced ? lastPieces : nil) }

    /// Kept for `piecesInPlace` when the pieces are taken back.
    func keepPieces() {
        if let layout = state.splitLayout { lastPieces = layout } else if state.split == nil { lastPieces = nil }
    }
}
