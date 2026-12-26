import Foundation

// The filaments in the user's printer, as Bambu's cloud reports them, for the window to offer as
// colours and for the agent to design with. Reading them only reads: nothing here can start a print.

/// One spool the printer can print from: an AMS slot or the spool outside it.
public struct LoadedFilament: Hashable, Sendable {
    public enum Place: Hashable, Sendable {
        /// Bambu's number for an AMS slot: 1 to 4 in the first AMS, 5 to 8 in the second.
        case slot(Int)
        /// The spool outside the AMS.
        case outside
        /// One of Bambu's standard colours, which says nothing about what is in the printer.
        case standard
    }

    public var place: Place
    /// "PLA". `nil` for an empty slot.
    public var material: String?
    /// `#RRGGBB`.
    public var colour: String?
    /// What Bambu calls the colour, such as "Jade White", where it says.
    public var name: String?

    public init(_ place: Place, material: String?, colour: String?, name: String? = nil) {
        self.place = place
        self.material = material
        self.colour = colour
        self.name = name
    }

    public var isEmpty: Bool { material == nil }

    /// "PLA · slot 3", "Empty · slot 2", "PLA · outside spool", or a standard colour's name.
    public var label: String {
        switch place {
        case .slot(let slot): "\(material ?? "Empty") · slot \(slot)"
        case .outside: "\(material ?? "Empty") · outside spool"
        case .standard: name ?? material ?? "Filament"
        }
    }
}

/// The filaments the window offers: those in the printer, or Bambu's standard colours when the
/// printer cannot be read, with the reason.
public struct LoadedFilaments: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        /// Read from the printer of this name.
        case printer(String)
        /// Not read: Bambu's standard colours, with one line that says why.
        case standard(String)
    }

    public var source: Source
    public var filaments: [LoadedFilament]

    public init(source: Source, filaments: [LoadedFilament]) {
        self.source = source
        self.filaments = filaments
    }

    public var isFromPrinter: Bool { if case .printer = source { true } else { false } }

    /// Bambu's standard colours, with the reason they stand in for the printer's.
    public static func standard(_ reason: String) -> LoadedFilaments {
        LoadedFilaments(source: .standard(reason), filaments: standardColours)
    }

    /// Bambu PLA Basic in the colours most often loaded.
    public static let standardColours: [LoadedFilament] = [
        ("Jade White", "#FFFFFF"), ("Black", "#000000"), ("Gray", "#8E9089"), ("Red", "#C12E1F"), ("Orange", "#FF6A13"),
        ("Yellow", "#F4EE2A"), ("Bambu Green", "#00AE42"), ("Cyan", "#0086D6"), ("Blue", "#0A2989"), ("Purple", "#5E43B7"),
        ("Pink", "#F55A74"), ("Brown", "#9D432C"),
    ].map { LoadedFilament(.standard, material: "PLA", colour: $0.1, name: $0.0) }

    /// Whether a spool of this colour is in the printer. Always false for standard colours: they
    /// say nothing about what is loaded.
    public func isLoaded(_ colour: String?) -> Bool {
        guard isFromPrinter, let colour else { return false }
        return filaments.contains { $0.colour?.uppercased() == colour.uppercased() }
    }

    /// The filament in the printer of this colour, if one is loaded.
    public func loaded(_ colour: String?) -> LoadedFilament? {
        guard isFromPrinter, let colour else { return nil }
        return filaments.first { $0.colour?.uppercased() == colour.uppercased() }
    }
}

/// How the app stands with the user's Bambu account. The account's details are not here: only
/// what the window and Settings say.
public enum BambuLink: Hashable, Sendable {
    case signedOut
    /// The saved pass is no longer accepted.
    case expired
    /// Signed in, and looking for the printer or connecting to it.
    case connecting
    /// The account has no printer.
    case noPrinter
    /// Signed in, but the printer's report did not come, with what went wrong.
    case unreachable(String)
    /// The printer of this name reports these filaments.
    case connected(printer: String, filaments: [LoadedFilament])
}

/// What signing in asks for next.
public enum BambuSignInStep: Hashable, Sendable {
    case signedIn
    /// Bambu emailed a code to the address.
    case emailCode
    /// The account has two-step sign-in: the code from the user's authenticator app.
    case twoFactorCode
}

/// What Bambu's cloud refused or could not do, in words for the user.
public struct BambuProblem: LocalizedError, Hashable, Sendable {
    public var message: String
    /// The pass has expired, or the account refused it: signing in again is the way on.
    public var needsSignIn: Bool

    public init(_ message: String, needsSignIn: Bool = false) {
        self.message = message
        self.needsSignIn = needsSignIn
    }

    public var errorDescription: String? { message }
}

/// The user's Bambu account, as the app uses it: signing in, and reading the printer's filaments.
/// It reads status and nothing else, and asks the printer for its state once per connection.
public protocol BambuAccount: AnyObject, Sendable {
    /// Starts signing in. Where Bambu wants a code, it has been asked to send it.
    func signIn(email: String, password: String) async throws -> BambuSignInStep
    /// Finishes signing in with the code that was emailed, or the one from an authenticator app.
    func finish(email: String, code: String, step: BambuSignInStep) async throws -> BambuSignInStep
    func signOut() async
    /// Connects, if there is a saved pass, and calls `update` whenever the link or the filaments
    /// change, until `stop` or `signOut`.
    func follow(_ update: @escaping @MainActor @Sendable (BambuLink) -> Void) async
    func stop() async
}
