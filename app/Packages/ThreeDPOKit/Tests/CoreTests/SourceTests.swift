import Core
import Foundation
import Testing

@Suite struct SourceTests {
    @Test(arguments: [
        ("  https://example.com/en/models/12-knob  ", "https://example.com/en/models/12-knob"),
        ("example.com/models/12", "https://example.com/models/12"),
        ("https://example.com/models/12#profileId-3", "https://example.com/models/12#profileId-3"),
        // Whatever a download link is signed with is never kept.
        ("https://example.com/models/12?at=1&key=secret&uid=9", "https://example.com/models/12"),
        ("https://name:word@example.com/models/12", "https://example.com/models/12"),
    ])
    func aPageLinkIsKeptWithoutWhatItDoesNotNeed(pasted: String, kept: String) {
        #expect(SourceAttribution.pageLink(from: pasted) == kept)
        #expect(SourceAttribution(pageLink: pasted).pageURL?.absoluteString == kept)
    }

    @Test(arguments: [
        "", "   ", "a knob", "knob", "file:///etc/passwd", "javascript:alert(1)", "bambu-connect://import-file?path=x",
        "bambustudioopen://https%3A%2F%2Fexample.com", "https://files.bblmw.com/a.3mf?key=1", "https://BBLMW.com/a.3mf",
    ])
    func whatIsNotAWebPageIsNotKept(pasted: String) {
        #expect(SourceAttribution.pageLink(from: pasted) == nil)
        #expect(SourceAttribution(pageLink: pasted).pageURL == nil)
    }

    @Test func aSourceSavedBeforeItHadADescriptionStillOpens() throws {
        let old = Data(#"{"title": "Knob", "fileIDs": {}}"#.utf8)
        #expect(try JSONDecoder().decode(SourceAttribution.self, from: old) == SourceAttribution(title: "Knob"))
    }

    @Test func onlyALicenceThatSaysSoAllowsSharing() {
        let allowed: [LicenceTerms.RemixSharing: Bool] = [
            .allowed: true, .underTheSameLicence: true, .onlyOnMakerWorld: false, .forbidden: false, .unknown: false,
        ]
        for (sharing, may) in allowed {
            #expect(LicenceTerms(sharing: sharing, requiresCredit: true, allowsCommercialUse: nil).allowsSharingRemix == may)
        }
        #expect(!LicenceTerms.unknown.allowsSharingRemix)
    }
}
