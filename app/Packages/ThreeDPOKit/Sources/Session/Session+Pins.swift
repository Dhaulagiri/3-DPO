import Core
import DesignDocument
import Foundation

/// Why a request with pins was not sent.
enum PinProblem: LocalizedError {
    /// The part has been built again since these pins were placed, and there is nothing under them.
    case notOnThePart([Int])
    case onEarlierIteration

    var errorDescription: String? {
        switch self {
        case .notOnThePart(let numbers):
            let one = numbers.count == 1
            let which = numbers.map(String.init).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
            return "\(one ? "Pin" : "Pins") \(which) \(one ? "is" : "are") no longer on the part, because the part has changed since. "
                + "The request was not sent. Move \(one ? "the pin" : "the pins") onto the part and send it again."
        case .onEarlierIteration:
            return "The pins are on an earlier iteration, and only the current part can be changed. "
                + "The request was not sent. Restore that iteration first, or put the pins on the current part."
        }
    }
}

extension Session {
    /// The iteration whose part is on screen as the current one: the head, or the last before it
    /// that built.
    var iterationOfPart: Iteration.ID? {
        guard let head = package.head else { return nil }
        return package.lineage(of: head).first { package.iteration($0)?.metrics != nil }
    }

    /// What the agent is told about a request's pins, or `nil` if it has none. Runs inside a job,
    /// after anything that was still building.
    ///
    /// What the engine says of each spot is put beside the request in the conversation too, with
    /// the iteration it is about: a parameter change that was on its way when the request was sent
    /// has become one by now.
    func describePins(of prompt: Prompt, in item: TranscriptItem) async -> Result<String?, any Error> {
        guard !prompt.pins.isEmpty, !isCalledOff else { return .success(nil) }
        guard let engine else { return .success(nil) }  // The design could not be prepared, which has been said.
        do {
            var found: [(pin: Pin, spot: SpotReference)] = []
            var lost: [Int] = []
            for pin in prompt.pins {
                if let spot = try await engine.describeSpot(pin.pick) { found.append((pin, spot)) } else { lost.append(pin.number) }
            }
            // The design may have been closed or the turn stopped meanwhile. Then nothing is kept.
            guard !isCalledOff else { return .success(nil) }
            guard lost.isEmpty else { throw PinProblem.notOnThePart(lost) }
            var item = item
            item.pinned = PinnedRequest(iteration: iterationOfPart, pins: found.map { SentPin($0.pin, at: $0.spot) })
            package.update(item)
            // Without the picture the agent still has the words.
            let picture = prompt.pinPicture.flatMap { try? folder.write(pinPicture: $0) }
            return .success(AgentText.pins(found, picture: picture, front: current?.mesh.front))
        } catch {
            return .failure(error)
        }
    }
}
