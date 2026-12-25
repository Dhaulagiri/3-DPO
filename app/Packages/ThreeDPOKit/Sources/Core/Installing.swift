import Foundation

// Installing a program the app needs and did not find: what the views ask for, and what does it.
// The downloads are injected, as links are: only the app target makes a downloader that reaches
// the network, and every test gets the stand-in from TestSupport.

/// What the app is about to fetch, for the person to read before they agree to it.
public struct InstallOffer: Hashable, Sendable {
    public var tool: ExternalTool
    /// The exact address it is fetched from.
    public var address: URL
    /// `nil` when it is not known beforehand.
    public var bytes: Int64?
    /// Where the program will be, as a person reads it: “the Applications folder”.
    public var destination: String
    /// For a maker's own installer: the exact command that is run.
    public var command: String?
    /// The sum the maker publishes for the file, where they do.
    public var sha256: String?

    public init(tool: ExternalTool, address: URL, bytes: Int64? = nil, destination: String, command: String? = nil, sha256: String? = nil) {
        self.tool = tool
        self.address = address
        self.bytes = bytes
        self.destination = destination
        self.command = command
        self.sha256 = sha256
    }
}

public enum InstallStep: Hashable, Sendable {
    case downloading(received: Int64, total: Int64?)
    /// Looking at who signed it and whether Apple has checked it.
    case checking
    case copying
    /// The maker's own installer is at work.
    case runningInstaller
}

/// Why an install stopped, as a sentence for the person.
public struct InstallProblem: LocalizedError, Hashable, Sendable {
    public var message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

/// Installs one program. It is stopped by cancelling the task that waits for it.
public protocol ToolInstaller: Sendable {
    /// Finds out what would be fetched. Installs nothing.
    func offer(for tool: ExternalTool) async throws -> InstallOffer
    /// Carries out an offer the person has agreed to.
    func install(_ offer: InstallOffer, report: @escaping @Sendable (InstallStep) -> Void) async throws
}

/// Fetches one file.
public protocol FileDownloader: Sendable {
    /// - Parameters:
    ///   - file: Where to put it. Nothing is there yet, and nothing is left there on failure.
    ///   - hosts: The only hosts it may come from, whatever the address leads on to.
    ///   - limit: The most bytes to take.
    ///   - progress: How much has arrived, and how much there is where that is known.
    func download(
        _ address: URL, to file: URL, from hosts: Set<String>, limit: Int64, progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws
}

extension ExternalTool {
    /// Who makes the program. `nil` for the app's own Python.
    public var maker: String? {
        switch self {
        case .bambuStudio, .bambuConnect: "Bambu Lab"
        case .claude: "Anthropic"
        case .codex: "OpenAI"
        case .python: nil
        }
    }
}
