import Core
import Foundation

extension Session {
    // MARK: DesignActions

    public func selectFace(_ pick: FacePick?) {
        selectionAsked += 1
        guard let pick else {
            liveSelection = nil
            return showSelectionParameters()
        }
        // A click on an earlier iteration's part is not a click on this design's faces.
        guard state.previewing == nil, !isClosed else { return }
        let asked = selectionAsked
        work.add { [self] in
            guard asked == selectionAsked, let engine, state.previewing == nil else { return }
            do {
                let reference = try await engine.describeFace(pick)
                guard asked == selectionAsked else { return }
                state.selection = Selection(reference: reference, face: reference.signature.isPoint ? nil : pick.face)
                showSelectionParameters()
            } catch {
                engineFailed(error)
            }
        }
    }

    // MARK: keeping the selection across rebuilds

    /// The selection, wherever it is kept: it is put aside while an earlier iteration is on screen.
    var liveSelection: Selection? {
        get { state.previewing == nil ? state.selection : selectionBeforePreview }
        set { if state.previewing == nil { state.selection = newValue } else { selectionBeforePreview = newValue } }
    }

    /// Finds the selected face in the part that was just built. A face is never kept by its
    /// number, which changes from one build to the next, but by what it is and where.
    ///
    /// The engine always answers with the nearest face of the same kind, however far away, so
    /// this decides whether that is still the same face. If it is not, the selection stays, to
    /// say what was pointed at, with no face to light up.
    ///
    /// - Parameter sameCode: Only numbers changed, so the face is still there and may have
    ///   moved a long way. Otherwise the code may be different and a face that is not close to
    ///   where it was is taken to be another face.
    func refindSelection(sameCode: Bool, partSize: [Double]? = nil) async {
        defer { showSelectionParameters() }
        guard var selection = liveSelection, !selection.reference.signature.isPoint, let engine else { return }
        let asked = selectionAsked
        var found: Int?
        if let face = try? await engine.resolve(selection.reference.signature),
           let now = try? await engine.describeFace(FacePick(face: face)),
           FaceMatch.isSameFace(selection.reference.signature, now.signature, partSize: partSize ?? current?.size ?? [], sameCode: sameCode) {
            found = face
            // As it is now: a hole that was widened is described with its new diameter.
            selection.reference = now
        }
        // The user may have clicked something else while the engine answered.
        guard asked == selectionAsked else { return }
        selection.face = found
        liveSelection = selection
    }

    /// Which parameters move the selected face, from the last full build.
    func showSelectionParameters() {
        let face = state.previewing == nil ? state.selection?.face : nil
        let names = face.map { face in parameterEffects.filter { $0.faces.contains(face) }.map(\.parameter) } ?? []
        if state.selectionParameters != names { state.selectionParameters = names }
    }
}

/// Whether the face found after a rebuild is the one that was selected before it.
enum FaceMatch {
    /// How far a face may have moved and still be the same face, as a share of the part's
    /// diagonal. After a parameter change every face is still there, so the nearest of its kind
    /// within half the part is taken. After the code changed, a face that is gone has usually
    /// left a different one of the same kind somewhere else, so the limit is tight.
    static let reachSameCode = 0.5
    static let reachNewCode = 0.15
    /// Never tighter than this, in millimetres, however small the part.
    static let leastReach = 2.0
    /// A flat face that now points more than 45° away is a different face.
    static let leastAlignment = 0.5.squareRoot()

    /// Signatures are the toolkit's: centre x, y, z, the square root of the area, the normal of a
    /// flat face (zeros otherwise), and the radius of a round one (zero otherwise).
    static func isSameFace(_ before: FaceSignature, _ after: FaceSignature, partSize: [Double], sameCode: Bool) -> Bool {
        guard before.type == after.type, before.vector.count == after.vector.count else { return false }
        // Not the toolkit's signature: nothing is known about it but whether it is the same.
        guard before.vector.count == 8 else { return before.vector == after.vector }
        let (a, b) = (before.vector, after.vector)
        let normalA = Array(a[4...6]), normalB = Array(b[4...6])
        let lengths = length(normalA) * length(normalB)
        if lengths > 0, zip(normalA, normalB).map(*).reduce(0, +) / lengths < leastAlignment { return false }
        let moved = length(zip(a[0...2], b[0...2]).map(-))
        let reach = max(leastReach, length(partSize) * (sameCode ? reachSameCode : reachNewCode))
        return moved <= reach
    }

    private static func length(_ vector: [Double]) -> Double {
        vector.map { $0 * $0 }.reduce(0, +).squareRoot()
    }
}
