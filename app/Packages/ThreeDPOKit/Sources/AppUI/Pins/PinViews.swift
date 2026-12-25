import Core
import SwiftUI
import Viewport

/// A pin's number as it is on the part: in a disc of ink, or in a ring for a pin of an earlier request.
struct PinBadge: View {
    @Environment(\.look) private var look
    let number: Int
    var isSent = false

    var body: some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .bold).width(.condensed)).monospacedDigit()
            .foregroundStyle(isSent ? look.colours.pin : look.colours.pinNumber)
            .frame(width: 17, height: 17)
            .background(isSent ? look.colours.pinNumber : look.colours.pin, in: .circle)
            .overlay { Circle().strokeBorder(look.colours.pin, lineWidth: 1.5) }
    }
}

/// One pin in a list: its number and the beginning of its note. A press selects it.
struct PinChip: View {
    @Environment(\.look) private var look
    let number: Int
    let note: String
    let spoken: String
    var isSent = false
    var isSelected = false
    /// `nil` where it cannot be pressed.
    var select: (() -> Void)?
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            if let select {
                Button(action: select) { label.contentShape(.rect) }.buttonStyle(.plain)
                    .accessibilityLabel(spoken).accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("\(isSent ? "sent-" : "")pin-\(number)")
            } else {
                label.accessibilityElement(children: .ignore).accessibilityLabel(spoken)
            }
            if let remove {
                Button("Remove pin \(number)", systemImage: "xmark.circle.fill", action: remove)
                    .labelStyle(RemoveSymbol()).buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Remove pin \(number)").accessibilityLabel("Remove pin \(number)")
            }
        }
        .font(look.type.detail)
        .padding(.leading, 4).padding(.trailing, 8).padding(.vertical, 3)
        .background(look.colours.card, in: .capsule)
        .overlay { Capsule().strokeBorder(isSelected ? look.colours.captionBorder : look.colours.cardBorder, lineWidth: isSelected ? 1.5 : 1) }
        .help(note.isEmpty ? "Pin \(number), without a note" : note)
        .accessibilityElement(children: .contain)
    }

    private var label: some View {
        HStack(spacing: 5) {
            PinBadge(number: number, isSent: isSent)
            Text(note.isEmpty ? "No note" : note).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(note.isEmpty ? .secondary : .primary)
        }
    }
}

/// The pins of the request being written: a chip for each, and the note of the selected one.
struct RequestPins: View {
    @Environment(\.look) private var look
    let model: WindowModel

    var body: some View {
        if !model.pins.list.isEmpty {
            ChipRows {
                ForEach(model.pins.list) { pin in
                    PinChip(number: pin.number, note: pin.line, spoken: model.spokenName(of: pin), isSelected: model.pins.selected == pin.number) {
                        if model.pins.selected == pin.number { model.finishNote() } else { model.select(pin: pin.number, focusingNote: true) }
                    } remove: { model.removePin(pin.number) }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Pins in this request")
            if let selected = model.pins.selected, let pin = model.pins.list.pin(selected) {
                PinNote(model: model, pin: pin).id(pin.number)
            }
            let named = model.removedPinsNamed
            if !named.isEmpty {
                let numbers = named.map(String.init).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
                Label("Your words name \(named.count == 1 ? "pin" : "pins") \(numbers), which you removed.", systemImage: "exclamationmark.triangle")
                    .font(look.type.detail).fixedSize(horizontal: false, vertical: true)
            }
        } else if let notice = model.pins.notice {
            Label(notice, systemImage: "info.circle").font(look.type.detail).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the selected pin says and where it is, with what can be done to it.
private struct PinNote: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let pin: Pin
    @State private var note = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pin \(pin.number) · \(model.faceName(of: pin))").fontWeight(.medium).lineLimit(1)
                    Text(model.spot(of: pin.point)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                .spoken("\(model.spokenName(of: pin)). \(model.spoken(model.spot(of: pin.point)))")
                Spacer(minLength: 0)
                Button("Move") { model.movePin(pin.number) }
                    .disabled(!model.canPlacePins)
                    .help("Choose another spot for this pin. You can also drag it on the part.")
                    .accessibilityLabel("Move pin \(pin.number)")
                Button("Remove") { model.removePin(pin.number) }.accessibilityLabel("Remove pin \(pin.number)")
            }
            .font(look.type.detail)
            TextField("What should change here?", text: $note, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...4)
                .focused($isFocused)
                .onSubmit { model.finishNote() }
                .onKeyPress(.escape) { model.finishNote(); return .handled }
                .accessibilityLabel("Note for pin \(pin.number)")
                .accessibilityIdentifier("pin-note")
            if left <= 50 {
                Text(left == 1 ? "1 character left" : "\(left) characters left").font(look.type.detail).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .padding(8)
        .background(look.colours.card, in: .rect(cornerRadius: look.shape.card))
        .overlay { RoundedRectangle(cornerRadius: look.shape.card).strokeBorder(look.colours.cardBorder) }
        .onAppear { note = pin.note }
        .onChange(of: note) {
            // The field would go on showing what the list does not take.
            if note.count > Pin.longestNote { note = String(note.prefix(Pin.longestNote)) }
            model.setNote(note, of: pin.number)
        }
        .onChange(of: model.pins.noteWantsFocus, initial: true) {
            guard model.pins.noteWantsFocus else { return }
            // The field may not be in the window yet.
            DispatchQueue.main.async {
                model.pins.noteWantsFocus = false
                isFocused = true
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var left: Int { Pin.longestNote - note.count }
}

/// What a click on the part does while pins are being placed, and how to stop.
struct PlacingBanner: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let placing: ViewportPins.Placing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                switch placing {
                case .new: Text("Click where pin \(model.pins.list.nextNumber) goes")
                case .moving(let number): Text("Click where pin \(number) goes now")
                }
                Text(placing == .new ? "Press Done to select faces again." : "Its note stays with it.")
                    .font(look.type.detail).foregroundStyle(.secondary)
            }
            Button(placing == .new ? "Done" : "Cancel") { model.stopPlacing() }.accessibilityIdentifier("stop-placing")
        }
        .floats()
    }
}

/// Whose pins are on the part when they are not those being written: an earlier request's, which
/// can be read and not changed.
struct EarlierPinsCard: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let request: TranscriptItem
    private var pins: [SentPin] { request.pinned?.pins ?? [] }

    /// What the card and the line above it take of the part's area, for the part to be kept clear of.
    static let height: CGFloat = 116

    private var title: String {
        let count = pins.count == 1 ? "1 pin" : "\(pins.count) pins"
        return if case .user(let text, _, _) = request.kind { "\(count) from your request “\(text)”" } else { "\(count) from an earlier request" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).fontWeight(.semibold).lineLimit(1).truncationMode(.tail).help(title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let place = model.earlierRequestPlace {
                    Text("\(place.number) of \(place.count)").foregroundStyle(.secondary).monospacedDigit()
                        .accessibilityLabel("Request \(place.number) of \(place.count)")
                    Button("Show Earlier Request", systemImage: "chevron.left") { model.stepEarlierRequest(by: -1) }
                        .labelStyle(.iconOnly).disabled(place.number == 1)
                    Button("Show Later Request", systemImage: "chevron.right") { model.stepEarlierRequest(by: 1) }
                        .labelStyle(.iconOnly).disabled(place.number == place.count)
                }
                if model.state.previewing == nil { Button("Done") { model.closeEarlierRequest() } }
            }
            if let pin = pins.first(where: { $0.number == model.pins.selectedSent }) {
                HStack(alignment: .top, spacing: 6) {
                    PinBadge(number: pin.number, isSent: true)
                    Text(pin.note.isEmpty ? "No note" : pin.note).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .spoken("\(model.spokenName(of: pin)). \(model.spoken(model.spot(of: pin.point)))")
                }
            } else {
                Text(pins.count == 1 ? "Click the pin to read its note." : "Click a pin to read its note.").foregroundStyle(.secondary)
                    .frame(minHeight: 17)
            }
        }
        .font(.callout).controlSize(.small)
        .padding(10)
        .frame(maxWidth: 420, alignment: .leading)
        .onPaper()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pins from an earlier request")
    }
}

/// Chips in rows, as many to a row as fit, which scroll once they are taller than `most`,
/// which cuts a row in half so that it shows.
struct ChipRows<Content: View>: View {
    var most: CGFloat = 97
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 24

    var body: some View {
        ScrollView {
            Rows { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, most))
    }

    private struct Rows: Layout {
        private let space: CGFloat = 5
        /// The widest a chip gets, so that two go side by side in the narrowest inspector.
        private func size(_ chip: LayoutSubview, in width: CGFloat) -> CGSize {
            let own = chip.sizeThatFits(.unspecified), most = max(110, (width - space) / 2)
            return own.width <= most ? own : CGSize(width: most, height: own.height)
        }

        private func places(_ chips: Subviews, in width: CGFloat) -> (places: [CGRect], height: CGFloat) {
            var places: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
            for chip in chips {
                let size = size(chip, in: width)
                if x > 0, x + size.width > width + 0.5 { (x, y, row) = (0, y + row + space, 0) }
                places.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
                x += size.width + space
                row = max(row, size.height)
            }
            return (places, y + row)
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 280
            return CGSize(width: width, height: places(subviews, in: width).height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            for (chip, place) in zip(subviews, places(subviews, in: bounds.width).places) {
                chip.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
            }
        }
    }
}
