import Core
import SwiftUI

/// The first-run message: what the app needs and did not find, what each is for, and how to get it.
struct SetupView: View {
    @Environment(\.look) private var look
    let setup: AppSetup
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Wordmark(height: 30).padding(.bottom, 4)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(consequence).foregroundStyle(.secondary)
            }
            if let problem = setup.problem {
                StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "The toolkit has a problem", detail: problem)
            }
            ForEach(setup.missing, id: \.self) { tool in
                rule
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(setup.name(tool)).font(.headline).accessibilityAddTraits(.isHeader)
                        Text(tool.purpose)
                        Text(setup.howToGet(tool)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button(setup.pageTitle(tool)) { setup.openPage(of: tool) }
                }
            }
            rule
            HStack {
                Button("Check Again") { setup.lookAgain() }
                Spacer()
                Button(setup.missing.isEmpty ? "Done" : "Continue", action: onContinue).keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 14)
        .frame(width: 548)
    }

    private var rule: some View { Rectangle().fill(look.colours.cardBorder).frame(height: 1) }

    private var title: String {
        if setup.appIsDamaged { return "This copy of 3-DPO is damaged" }
        if setup.missing.isEmpty { return setup.problem == nil ? "3-DPO has everything it needs" : "3-DPO is not set up completely" }
        return "\(setup.missing.count == 1 ? "Something" : "Some things") 3-DPO uses \(setup.missing.count == 1 ? "is" : "are") not on this Mac"
    }

    private var consequence: String {
        if setup.whyNothingBuilds != nil {
            return "Until this is put right no part can be built. You can still open designs and look at them."
        }
        if setup.missing.isEmpty { return "Close any design that is already open and open it again, so that it is picked up there too." }
        if AgentKind.allCases.allSatisfy({ setup.isMissing($0.tool) }) {
            return "Without an agent you can open designs, look at them and change their measurements, but not ask for anything new."
        }
        return "You can carry on without \(setup.missing.count == 1 ? "it" : "them")."
    }
}
