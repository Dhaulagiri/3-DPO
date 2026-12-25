import Core
import SwiftUI

/// How a program that was not found is got: installed from here with the maker's own download, or
/// fetched by the person from the maker's page. The same in the setup window and in Settings.
struct GetProgram: View {
    let tool: ExternalTool
    let setup: AppSetup

    private var installs: Installs { setup.installs }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch installs.state(tool) {
            case .idle: idle
            case .looking:
                Progress(words: "Finding the current version", fraction: nil) { installs.cancel(tool) }
            case .asking(let offer): InstallQuestion(offer: offer, installs: installs)
            case .working(let step):
                Progress(words: step.words(for: tool), fraction: step.fraction) { installs.cancel(tool) }
            case .installed: EmptyView()
            case .failed(let why):
                StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "\(tool.name) was not installed", detail: why)
                HStack {
                    Button("Try Again") { installs.ask(for: tool) }.accessibilityLabel("Try Again to Install \(tool.name)")
                    page
                }
                Note(setup.howToGet(tool))
            }
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if installs.canInstall(tool) {
                    Button("Install…") { installs.ask(for: tool) }.accessibilityLabel("Install \(tool.name)…")
                }
                page
            }
            VStack(alignment: .leading, spacing: 2) {
                if installs.canInstall(tool), let source = tool.source { Note(source) }
                Note(setup.howToGet(tool))
            }
        }
    }

    private var page: some View { Button(setup.pageTitle(tool)) { setup.openPage(of: tool) } }
}

/// What is about to be fetched and from where, for the person to agree to.
private struct InstallQuestion: View {
    @Environment(\.look) private var look
    let offer: InstallOffer
    let installs: Installs

    private var maker: String { offer.tool.maker ?? "its maker" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Install \(offer.tool.name)?").font(look.type.question).accessibilityAddTraits(.isHeader)
            Text(explanation).font(.callout)
            fact("From", "\(maker), at \(offer.address.absoluteString)")
            if let bytes = offer.bytes { fact("Size", InstallStep.megabytes(bytes)) }
            if let command = offer.command { fact("Command", command) }
            HStack {
                Button("Cancel") { installs.cancel(offer.tool) }.accessibilityLabel("Cancel Installing \(offer.tool.name)")
                Button("Download and Install") { installs.agree(to: offer) }.accessibilityLabel("Download and Install \(offer.tool.name)")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(look.colours.card, in: .rect(cornerRadius: look.shape.card))
        .overlay { RoundedRectangle(cornerRadius: look.shape.card).stroke(look.colours.cardBorder) }
        .accessibilityElement(children: .contain)
    }

    private var explanation: String {
        offer.command == nil
            ? "3-DPO downloads it, checks that it was signed by \(maker) and accepted by Apple, and puts it in \(offer.destination)."
            : "3-DPO downloads \(maker)’s own installer and runs it with the command below, under your account and without a password. The installer downloads \(offer.tool.name), puts it in \(offer.destination), and may add a line to your Terminal settings. 3-DPO then checks that the program was signed by \(maker) before using it."
    }

    private func fact(_ name: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).foregroundStyle(.secondary).frame(width: 62, alignment: .leading)
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(look.type.detail)
        .accessibilityElement(children: .combine)
    }
}

private struct Progress: View {
    let words: String
    let fraction: Double?
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction).progressViewStyle(.linear).accessibilityLabel(words)
                Text(words).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Button("Cancel", action: cancel)
        }
    }
}

extension ExternalTool {
    /// Where it would be fetched from, before anybody has asked for it. `nil` for what the app does
    /// not install.
    var source: String? {
        switch self {
        case .bambuStudio: "Installs from Bambu Lab’s releases at github.com/bambulab/BambuStudio, about 255 MB."
        case .claude: "Installs with Anthropic’s own installer, from claude.ai/install.sh."
        case .codex: "Installs with OpenAI’s own installer, from chatgpt.com/codex/install.sh."
        case .python, .bambuConnect: nil
        }
    }

    /// What is left to do once the app has installed it.
    var nextStep: String {
        switch self {
        case .bambuStudio: "It is in the Applications folder. There is nothing more to do."
        case .claude: "Open Terminal and run “\(AgentKind.claude.signInCommand)” once to sign in, or save an API key in Settings, under Agents."
        case .codex: "Sign in once, or save an API key: Settings, under Agents, says how."
        case .python, .bambuConnect: ""
        }
    }
}
