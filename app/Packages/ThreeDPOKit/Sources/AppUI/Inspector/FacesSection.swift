import Core
import SwiftUI

/// Every face of the part in words, to select one without pointing at it in the 3D view: with
/// VoiceOver, with the keyboard, or when a face is hidden behind the rest of the part. Choosing
/// one is the same as clicking it. An imported model has no faces, so it has no such section.
struct FacesSection: View {
    @Bindable var model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        let faces = state.shownFaces
        if !faces.isEmpty {
            Section {
                DisclosureRow(title: Text("^[\(faces.count) face](inflect: true)"), isOpen: $model.listsFaces)
                    .accessibilityIdentifier("faces")
                if model.listsFaces {
                    ForEach(faces.indices, id: \.self) { FaceRow(model: model, face: faces[$0], number: $0) }
                }
            } header: {
                Text("Faces")
            } footer: {
                if model.listsFaces {
                    let front = model.front.rawValue, right = model.front.right.rawValue
                    Text("+Z is up, \(front.replacing("-", with: "−")) is the front and \(right.replacing("-", with: "−")) is the right. Places are measured from the design’s own zero point.")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("Plus Z is up, \(spoken(front)) is the front and \(spoken(right)) is the right. Places are measured from the design’s own zero point.")
                }
            }
        }
    }

    /// "minus Y" for "-Y".
    private func spoken(_ side: String) -> String { side.replacing("-", with: "minus ").replacing("+", with: "plus ") }
}

private struct FaceRow: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let face: NamedFace
    let number: Int
    /// The piece it is on, in a part in several colours.
    private var piece: String? { model.pieceName(ofFace: number) }
    private var isSelected: Bool { model.state.selection?.face == number }

    var body: some View {
        Button { model.viewport.pick(face: number) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text((piece.map { "\($0) · " } ?? "") + model.shown(face.label))
                    Text(model.shown(face.place)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if isSelected { Image(systemName: "checkmark").foregroundStyle(look.colours.own) }
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // While a control is being moved the faces are still those of the last full build.
        .disabled(!model.state.pendingValues.isEmpty)
        .accessibilityLabel(model.spoken("\(face.label); \(face.place)") + (piece.map { "; on \($0)" } ?? ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("face-\(number)")
    }
}
