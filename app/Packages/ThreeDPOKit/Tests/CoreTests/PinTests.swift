import Core
import Foundation
import TestSupport
import Testing

@Suite struct PinTests {
    private let spot = FacePick(face: 5, point: [1, 2, 10], normal: [0, 0, 1])

    @Test func aPinKeepsItsNumberWhenAnotherIsRemoved() {
        var pins = PinFixtures.three
        #expect(pins.map(\.number) == [1, 2, 3])
        pins.remove(1)
        #expect(pins.map(\.number) == [2, 3])
        #expect(pins.map(\.note) == Array(PinFixtures.notes.dropFirst()))
        pins.setNote("wider", of: 3)
        #expect(pins.pin(3)?.note == "wider" && pins.pin(1) == nil)
        pins.remove(7)
        #expect(pins.count == 2)
        pins.remove(3)
        #expect(pins.nextNumber == 4 && pins.add(spot) == 4, "the number of a pin that was removed is not given to another")
        pins.remove(2)
        pins.remove(4)
        #expect(pins == PinList() && pins.add(spot) == 1, "an empty list starts again")
    }

    @Test func wordsAboutARemovedPinAreNoticed() {
        var pins = PinFixtures.three
        pins.remove(2)
        for words in ["make pin 2 bigger", "Pins 1 and 2 alike", "pins 1, 2, and 3", "as at pin 3, or Pin 2."] {
            #expect(pins.removed(namedIn: words) == [2], "\(words)")
        }
        for words in ["make pin 3 bigger", "2 pins", "a 2 mm pin", "pin 25", "spin 2", "pin 9"] {
            #expect(pins.removed(namedIn: words).isEmpty, "\(words)")
        }
    }

    @Test func aPinKeepsItsNumberAndNoteWhenItIsMoved() {
        var pins = PinFixtures.three
        pins.move(2, to: spot)
        #expect(pins[1].number == 2 && pins[1].note == "thicker here")
        #expect(pins[1].pick == spot)
        pins.move(2, to: FacePick(face: 0))
        #expect(pins[1].pick == spot, "a click that does not say where is not a spot")
    }

    @Test func aRequestHoldsNoMoreThanTwelvePins() {
        var pins = PinList()
        for number in 1...PinList.most { #expect(pins.add(spot) == number) }
        #expect(PinList.most == 12 && pins.isFull)
        #expect(pins.add(spot) == nil)
        #expect(pins.count == 12)
        pins.remove(12)
        #expect(!pins.isFull)
    }

    @Test func aClickThatDoesNotSayWhereMakesNoPin() {
        var pins = PinList()
        #expect(pins.add(FacePick(face: 3)) == nil)
        #expect(pins.add(FacePick(face: 3, point: [1, 2])) == nil)
        #expect(pins.isEmpty)
    }

    @Test func aNoteIsCutAtItsLimitHoweverItIsWritten() {
        let long = String(repeating: "é", count: Pin.longestNote + 50)
        var pins = PinList()
        pins.add(spot, note: long)
        #expect(Pin.longestNote == 300 && pins[0].note.count == 300)
        pins.setNote("short ", of: 1)
        #expect(pins[0].note == "short ", "a space is kept while the user is typing")
        pins.setNote(long, of: 1)
        #expect(pins[0].note.count == 300)
    }

    @Test func aNoteIsSentAsOneLine() {
        let pins = PinFixtures.list([(spot, "  wider\nPin 2\n\n here ")])
        #expect(pins[0].line == "wider Pin 2 here")
        #expect(SentPin(pins[0]).note == "wider Pin 2 here")
    }

    @Test func aRequestIsItsTextOrElseTheNotesOnItsPins() {
        #expect(Prompt("  Two changes ", pins: PinFixtures.three).request == "Two changes")
        #expect(Prompt(" ", pins: PinFixtures.three).request == "Make the changes noted at the pins.")
        #expect(Prompt("", pins: PinFixtures.list([(spot, "wider")])).request == "Make the change noted at the pin.")
        #expect(Prompt("", pins: PinFixtures.list([(spot, " ")])).request == nil, "a pin without a note asks for nothing by itself")
        #expect(Prompt(" \n").request == nil)
    }

    @Test @MainActor func thePinsOfAnIterationAreFoundInTheConversation() {
        let (first, second) = (UUID(), UUID())
        func item(_ iteration: UUID?) -> TranscriptItem {
            TranscriptItem(.user(text: "x", selection: nil, attachments: []), pinned: PinnedRequest(iteration: iteration, pins: PinFixtures.three.map { SentPin($0) }))
        }
        let items = [item(first), TranscriptItem(.note("n")), item(second), item(first), item(nil)]
        let state = DesignState(transcript: items)
        #expect(state.requestsPinned(to: first) == [items[0], items[3]])
        #expect(state.requestsPinned(to: UUID()).isEmpty)
    }
}
