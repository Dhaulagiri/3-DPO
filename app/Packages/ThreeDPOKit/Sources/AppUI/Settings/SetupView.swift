import Core
import SwiftUI

/// The first-run message: what the app needs and did not find, what each is for, and a way to install it.
struct SetupView: View {
    @Environment(\.look) private var look
    let setup: AppSetup
    let tallest: CGFloat
    let onContinue: () -> Void
    /// All of it at once is too tall for this screen.
    @State private var scrolls = false

    var body: some View {
        if scrolls {
            ScrollView { content }.frame(height: tallest)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Wordmark(height: 30).padding(.bottom, 4)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(consequence).foregroundStyle(.secondary)
            }
            if let problem = setup.problem {
                StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "The toolkit has a problem", detail: problem)
            }
            ForEach(setup.listedInSetup.filter { !agents.contains($0) }, id: \.self) { row($0) }
            if !listedAgents.isEmpty {
                if listedAgents.count > 1 {
                    rule
                    VStack(alignment: .leading, spacing: 3) {
                        Text("An agent, to design with").font(.headline).accessibilityAddTraits(.isHeader)
                        Text("Choose Claude Code or Codex, whichever you like. One is enough. It runs on this Mac under your own account, and what it does counts against your plan with its maker.")
                    }
                }
                ForEach(listedAgents, id: \.self) { row($0) }
            }
            rule
            HStack {
                Button("Check Again") { setup.lookAgain() }
                Spacer()
                Button(setup.toSetUp.isEmpty ? "Done" : "Continue", action: onContinue).keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 14)
        .frame(width: 548)
        .onGeometryChange(for: Bool.self) { $0.size.height > tallest } action: { scrolls = $0 }
    }

    private var agents: [ExternalTool] { AgentKind.allCases.map(\.tool) }
    private var listedAgents: [ExternalTool] { setup.listedInSetup.filter { agents.contains($0) } }

    @ViewBuilder private func row(_ tool: ExternalTool) -> some View {
        rule
        if !setup.isMissing(tool) {
            StatusRow(symbol: "checkmark.circle.fill", colour: \.passed, title: "\(setup.name(tool)) is installed", detail: tool.nextStep)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(setup.name(tool)).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(tool.purpose)
                }
                GetProgram(tool: tool, setup: setup)
            }
        }
    }

    private var rule: some View { Rectangle().fill(look.colours.cardBorder).frame(height: 1) }

    private var title: String {
        if setup.appIsDamaged { return "This copy of 3-DPO is damaged" }
        if setup.toSetUp.isEmpty { return setup.problem == nil ? "3-DPO has everything it needs" : "3-DPO is not set up completely" }
        return "\(setup.toSetUp.count == 1 ? "Something" : "Some things") 3-DPO uses \(setup.toSetUp.count == 1 ? "is" : "are") not on this Mac"
    }

    private var consequence: String {
        if setup.whyNothingBuilds != nil {
            return "Until this is put right no part can be built. You can still open designs and look at them."
        }
        if setup.toSetUp.isEmpty { return "Close any design that is already open and open it again, so that it is picked up there too." }
        if AgentKind.allCases.allSatisfy({ setup.isMissing($0.tool) }) {
            return "Without an agent you can open designs, look at them and change their measurements, but not ask for anything new."
        }
        return "You can carry on without \(setup.toSetUp.count == 1 ? "it" : "them")."
    }
}
