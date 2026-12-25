import Core
import Foundation

/// What a licence allows, from its name in the file. The terms are those of Bambu Lab's
/// Standard Digital File License and of Creative Commons.
///
/// Only a name that is wholly understood gives permission. Anything else, a word more than is
/// known included, is `unknown`, which the app takes as "you may not share this".
public enum LicenceRules {
    public static func terms(for licence: String?) -> LicenceTerms {
        guard let licence else { return .unknown }
        let words = licence.lowercased().replacing(/[^a-z0-9.]+/, with: " ").split(separator: " ").map(String.init)
        return makerWorld(words) ?? publicDomain(words) ?? creativeCommons(words) ?? .unknown
    }

    // MARK: MakerWorld's own

    private static func makerWorld(_ words: [String]) -> LicenceTerms? {
        let name = words.joined(separator: " ").replacing("licence", with: "license")
        // The variants, such as SDFL-C, say more after the name. Their text has not been read, and
        // none is taken to allow more than the standard one.
        if name.hasPrefix("standard digital file license") || words.first == "sdfl" {
            return LicenceTerms(sharing: .forbidden, requiresCredit: false, allowsCommercialUse: false)
        }
        if name.hasPrefix("makerworld exclusive license") {
            return LicenceTerms(sharing: .onlyOnMakerWorld, requiresCredit: true, allowsCommercialUse: false)
        }
        return nil
    }

    // MARK: Creative Commons

    private static func publicDomain(_ words: [String]) -> LicenceTerms? {
        let rest = words.filter { !["cc", "creative", "commons", "1.0", "universal", "license", "licence", "dedication"].contains($0) }
        guard rest == ["cc0"] || rest == ["0"] && words.first == "cc" || rest == ["public", "domain"]
                || rest == ["cc0", "public", "domain"] else { return nil }
        return LicenceTerms(sharing: .allowed, requiresCredit: false, allowsCommercialUse: true)
    }

    private enum Condition { case attribution, nonCommercial, noDerivatives, shareAlike }

    private static let conditions: [String: Condition] = [
        "by": .attribution, "attribution": .attribution,
        "nc": .nonCommercial, "noncommercial": .nonCommercial,
        "nd": .noDerivatives, "noderivatives": .noDerivatives, "noderivs": .noDerivatives,
        "sa": .shareAlike, "sharealike": .shareAlike,
    ]
    /// Words that say nothing about what is allowed.
    private static let plain: Set<String> = [
        "cc", "creative", "commons", "license", "licence", "international", "unported", "generic", "1.0", "2.0", "2.5", "3.0", "4.0",
    ]

    private static func creativeCommons(_ words: [String]) -> LicenceTerms? {
        let name = words.joined(separator: " ")
            .replacing("non commercial", with: "noncommercial")
            .replacing("no derivatives", with: "noderivatives").replacing("no derivs", with: "noderivs")
            .replacing("share alike", with: "sharealike")
        var found: Set<Condition> = []
        for word in name.split(separator: " ").map(String.init) where !plain.contains(word) {
            guard let condition = conditions[word] else { return nil }
            found.insert(condition)
        }
        // Every licence but CC0 asks for credit, and none has both of the last two.
        guard found.contains(.attribution), !found.isSuperset(of: [.noDerivatives, .shareAlike]) else { return nil }
        return LicenceTerms(
            sharing: found.contains(.noDerivatives) ? .forbidden : found.contains(.shareAlike) ? .underTheSameLicence : .allowed,
            requiresCredit: true, allowsCommercialUse: !found.contains(.nonCommercial))
    }
}
