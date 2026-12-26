import Core
import Foundation

/// A print quality, and whether the user chose it or the agent did.
struct QualityChoice: Equatable, Sendable {
    var quality: PrintQuality
    var isTheUsers: Bool
}

// The print quality is kept in the design's own printer.toml, as the supports are, because the build
// goes by it too: it counts the layers for what the colours cost. Unlike them it can be undone.
extension Session {
    // MARK: DesignActions

    public func setQuality(_ quality: PrintQuality) {
        guard !state.parametersLocked, !isClosed, !state.supportsAreTheDesigners, let before = qualityChoice, before.quality != quality,
              state.offer(of: quality)?.problem.isEmpty ?? true else { return }
        commitTweakNow()
        commitColoursNow()
        let choice = QualityChoice(quality: quality, isTheUsers: true)
        putBack(choice)
        recordQuality(from: before, to: choice)
    }

    private var qualityChoice: QualityChoice? {
        printer.map { QualityChoice(quality: $0.quality, isTheUsers: record.qualityIsTheUsers) }
    }

    private func recordQuality(from: QualityChoice, to: QualityChoice) {
        recordChoice("Change Print Quality", from: from, to: to) { [weak self] in self?.putBack($0) }
    }

    /// The quality chosen, or the one before or after an undone choice. Other settings stay as they are now.
    private func putBack(_ choice: QualityChoice) {
        guard var settings = printer, qualityChoice != choice else { return }
        record.qualityIsTheUsers = choice.isTheUsers
        endPreview()
        if settings.quality != choice.quality {
            settings.quality = choice.quality
            adopt(settings)
        }
        record.notesForAgent.removeAll { $0.hasPrefix(AgentText.qualityPrefix) }
        tellAgent(AgentText.quality(choice))
    }

    // MARK: the agent's choice

    /// What came of the agent's choice.
    enum AgentsQuality {
        case taken
        /// It was left as it was, and this is why. The part is sliced all the same.
        case left(String)
        /// It could not be done, and nothing is sliced.
        case failed(String)
    }

    /// The same choice made by the agent, as its own undo step. What the user chose stays, unless they
    /// have asked the agent for another. Runs inside a job, before a build.
    func setQualityForAgent(_ quality: PrintQuality, askedFor: Bool) async -> AgentsQuality {
        guard let before = qualityChoice, var settings = printer else {
            return .failed("The design’s printer settings are not complete. The user has to choose a printer in Settings first.")
        }
        // The agent may have changed the part since it was last built.
        if isPrintedAsDesigned(WorkingFolder.hash(folder.code() ?? "")) {
            return .left("this project is printed as its designer set it up, so its print quality was left alone. It can be chosen once the part is changed, or once the user chooses 3-DPO’s own settings.")
        }
        if before.isTheUsers, !askedFor, before.quality != quality {
            return .left("the user chose the print quality \(before.quality.title) in the app, so it was kept. If you think \(quality.title) would be better, tell them why.")
        }
        if let problem = state.offer(of: quality)?.problem, !problem.isEmpty { return .failed("\(problem) Nothing was changed.") }
        let choice = QualityChoice(quality: quality, isTheUsers: askedFor || before.isTheUsers)
        guard choice != before else { return .taken }
        if quality != before.quality {
            settings.quality = quality
            if let problem = await keepForAgent(settings) { return .failed(problem) }
            log(.note(Words.quality(quality, by: state.agent)))
        }
        record.qualityIsTheUsers = choice.isTheUsers
        if quality != before.quality { recordQuality(from: before, to: choice) }
        return .taken
    }
}
