import Core
import Observation
import SwiftUI

/// The user's Bambu account as Settings and the windows show it: whether they are signed in, the
/// step of signing in they are at, and the filaments their printer reports. The password and the
/// pass are never kept here.
@MainActor @Observable
public final class BambuAccountModel {
    enum Stage: Equatable {
        case form
        /// Waiting for the code that this step asks for, for the address signed in with.
        case code(BambuSignInStep, email: String)
    }

    private(set) var link: BambuLink = .connecting
    private(set) var stage: Stage = .form
    private(set) var problem: String?
    private(set) var isWorking = false
    @ObservationIgnored private let account: any BambuAccount

    public init(_ account: any BambuAccount) {
        self.account = account
        Task { await account.follow { [weak self] in self?.link = $0 } }
    }

    /// What the windows offer as colours.
    public var filaments: LoadedFilaments {
        switch link {
        case .connected(let printer, let filaments): LoadedFilaments(source: .printer(printer), filaments: filaments)
        case .signedOut: .standard(Self.signedOutReason)
        case .expired: .standard("Bambu’s standard colors. Your Bambu sign-in has expired: sign in again in Settings, Printer.")
        case .connecting: .standard("Bambu’s standard colors, until your printer answers.")
        case .noPrinter: .standard("Bambu’s standard colors. Your Bambu account has no printer.")
        case .unreachable(let words): .standard("Bambu’s standard colors. \(words)")
        }
    }

    /// Said where there is no account at all, as in a launch with stand-ins.
    public static let signedOutReason = "Bambu’s standard colors. Sign in to your Bambu account in Settings, Printer, to see the filaments in your printer."

    var isSignedIn: Bool {
        switch link {
        case .signedOut, .expired: false
        default: true
        }
    }

    func signIn(email: String, password: String) {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        work {
            let step = try await self.account.signIn(email: email, password: password)
            self.stage = step == .signedIn ? .form : .code(step, email: email)
        }
    }

    func finish(code: String) {
        guard case .code(let step, let email) = stage else { return }
        work {
            _ = try await self.account.finish(email: email, code: code, step: step)
            self.stage = .form
        }
    }

    func startAgain() {
        stage = .form
        problem = nil
    }

    func signOut() {
        work { await self.account.signOut() }
    }

    private func work(_ job: @escaping @MainActor () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        problem = nil
        Task {
            do { try await job() } catch { problem = (error as? BambuProblem)?.message ?? error.localizedDescription }
            isWorking = false
        }
    }
}

/// The Bambu account, in Settings: signing in, the code Bambu sends, and what the printer reports.
struct BambuAccountSection: View {
    let model: BambuAccountModel
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""

    var body: some View {
        Section {
            if model.isSignedIn { status } else { signIn }
            if let problem = model.problem {
                StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "Not signed in", detail: problem)
            }
        } header: {
            Text("Bambu account")
        } footer: {
            Note("3-DPO reads which filaments are loaded in your printer, to offer their colors while you design. It does not send anything to the printer. Your sign-in is kept in your Keychain.")
        }
        .disabled(model.isWorking)
    }

    @ViewBuilder private var status: some View {
        HStack {
            switch model.link {
            case .connected(let printer, let filaments):
                let loaded = filaments.filter { !$0.isEmpty }.count
                StatusRow(symbol: "checkmark.circle.fill", colour: \.passed, title: "Signed in", detail: "\(printer): \(loaded) \(loaded == 1 ? "filament" : "filaments") loaded")
            case .unreachable(let words):
                StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "Signed in", detail: words)
            case .noPrinter:
                StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "Signed in", detail: "Your Bambu account has no printer.")
            default:
                StatusRow(symbol: "circle.dotted", colour: nil, title: "Signed in", detail: "Connecting to your printer…")
            }
            Spacer(minLength: 8)
            Button("Sign Out") { model.signOut() }.accessibilityLabel("Sign Out of Bambu")
        }
    }

    @ViewBuilder private var signIn: some View {
        if model.link == .expired, model.stage == .form {
            StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "Your Bambu sign-in has expired", detail: "Sign in again to see the filaments in your printer.")
        }
        switch model.stage {
        case .form:
            TextField("Email", text: $email).textContentType(.username)
            SecureField("Password", text: $password).textContentType(.password).onSubmit(start)
            Button("Sign In", action: start)
                .disabled(email.isEmpty || password.isEmpty)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel("Sign In to Bambu")
        case .code(let step, let address):
            Text(step == .twoFactorCode ? "Type the code from your authenticator app." : "Bambu emailed a code to \(address). Type it here.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("Code", text: $code).textContentType(.oneTimeCode).onSubmit(finish)
            HStack {
                Button("Start Again") {
                    code = ""
                    model.startAgain()
                }
                Spacer()
                Button("Sign In", action: finish).disabled(code.isEmpty).accessibilityLabel("Sign In to Bambu with the Code")
            }
        }
    }

    private func start() {
        guard !email.isEmpty, !password.isEmpty else { return }
        model.signIn(email: email, password: password)
        password = ""
    }

    private func finish() {
        guard !code.isEmpty else { return }
        model.finish(code: code)
        code = ""
    }
}
