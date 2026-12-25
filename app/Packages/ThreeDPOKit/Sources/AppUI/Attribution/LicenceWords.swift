import Core

/// A licence in plain words, for the source section and for the warning before sharing.
struct LicenceWords {
    let source: SourceAttribution
    let terms: LicenceTerms

    /// Terms nobody has worked out are taken as unknown, and so as not allowing anything.
    init(source: SourceAttribution, terms: LicenceTerms?) {
        self.source = source
        self.terms = terms ?? .unknown
    }

    var name: String { source.licence ?? "Not stated" }

    /// Whether a changed version may be shared.
    var sharing: String {
        switch terms.sharing {
        case .allowed: "You may share a changed version of this model."
        case .underTheSameLicence: "You may share a changed version of this model, if you share it under this same license."
        case .onlyOnMakerWorld: "You may share a changed version of this model on MakerWorld, and nowhere else."
        case .forbidden: "You may not share a changed version of this model."
        case .unknown:
            (source.licence == nil ? "The file does not say what its license is" : "3-DPO does not know this license")
                + ", so take it that you may not share this model or a changed version of it."
        }
    }

    /// Everything the terms ask for, one sentence to a line.
    var lines: [String] {
        var lines = [sharing]
        guard terms.sharing != .unknown else { return lines }
        if terms.requiresCredit { lines.append("Whoever shares it has to credit \(source.designer ?? "its designer").") }
        if terms.allowsCommercialUse == false { lines.append("It may not be used to earn money.") }
        return lines
    }
}
