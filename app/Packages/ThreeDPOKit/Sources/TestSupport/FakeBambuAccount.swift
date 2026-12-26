import Core
import Foundation

/// A Bambu account that answers at once, with made-up filaments. Nothing leaves the process.
public final class FakeBambuAccount: BambuAccount, @unchecked Sendable {
    /// Slots 1, 3 and 4 loaded, 2 empty.
    public static let filaments = [
        LoadedFilament(.slot(1), material: "PLA", colour: "#F2C43C"),
        LoadedFilament(.slot(2), material: nil, colour: nil),
        LoadedFilament(.slot(3), material: "PLA", colour: "#2F5FD0"),
        LoadedFilament(.slot(4), material: "PETG", colour: "#E8566E"),
    ]
    public static let printer = "Workshop P2S"

    private let lock = NSLock()
    private var update: (@MainActor @Sendable (BambuLink) -> Void)?
    private var signedIn: Bool
    /// What signing in with a password asks for next.
    public var step: BambuSignInStep
    /// What every request answers with instead, if anything.
    public var problem: BambuProblem?
    public private(set) var codes: [String] = []

    public init(signedIn: Bool = true, step: BambuSignInStep = .emailCode) {
        self.signedIn = signedIn
        self.step = step
    }

    public var link: BambuLink { lock.withLock { signedIn } ? .connected(printer: Self.printer, filaments: Self.filaments) : .signedOut }

    public func signIn(email: String, password: String) async throws -> BambuSignInStep {
        if let problem { throw problem }
        if step == .signedIn { await set(true) }
        return step
    }

    public func finish(email: String, code: String, step: BambuSignInStep) async throws -> BambuSignInStep {
        if let problem { throw problem }
        lock.withLock { codes.append(code) }
        await set(true)
        return .signedIn
    }

    public func signOut() async { await set(false) }

    public func follow(_ update: @escaping @MainActor @Sendable (BambuLink) -> Void) async {
        lock.withLock { self.update = update }
        let link = link
        await update(link)
    }

    public func stop() async {}

    /// Has the account say this, as a printer that goes away or a pass that expires would.
    public func say(_ link: BambuLink) async {
        let update = lock.withLock { self.update }
        await update?(link)
    }

    private func set(_ signedIn: Bool) async {
        lock.withLock { self.signedIn = signedIn }
        await say(link)
    }
}
