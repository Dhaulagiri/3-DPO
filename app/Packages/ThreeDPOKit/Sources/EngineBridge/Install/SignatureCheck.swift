import Core
import Foundation

public protocol SignatureChecking: Sendable {
    /// Throws an `InstallProblem` unless the program is whole, was signed by this maker and has
    /// been accepted by Apple.
    func check(_ item: URL, is identity: SigningIdentity) async throws
}

/// Asks macOS itself, with the `codesign` it comes with. Reads the program and starts nothing of it.
public struct MakerSignatures: SignatureChecking {
    public init() {}

    /// Signed with a Developer ID that Apple gave to this team, for this program.
    static func requirement(_ identity: SigningIdentity) -> String {
        "identifier \"\(identity.identifier)\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] "
            + "and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"\(identity.team)\""
    }

    public func check(_ item: URL, is identity: SigningIdentity) async throws {
        func passes(_ arguments: [String]) async throws -> Bool {
            try await ToolRun.run("/usr/bin/codesign", ["--verify"] + arguments + [item.path]).status == 0
        }
        guard try await passes(["--deep", "--strict"]) else {
            throw InstallProblem("What was downloaded is damaged or has been changed since it was signed. It has been deleted.")
        }
        guard try await passes(["--strict", "-R=\(Self.requirement(identity))"]) else {
            throw InstallProblem("What was downloaded is not signed by \(identity.maker). It has been deleted.")
        }
        // Asks Apple when the ticket is not in the program itself, as it cannot be for a command.
        guard try await passes(["--check-notarization", "-R=notarized"]) else {
            throw InstallProblem("macOS could not confirm that Apple has checked what was downloaded. It has been deleted.")
        }
    }
}

/// Runs one of the system's own programs to its end.
enum ToolRun {
    struct Result: Sendable {
        /// `nil` if a signal ended it.
        var status: Int32?
        var output: String
        var errors: String
    }

    static func run(
        _ program: String, _ arguments: [String], environment: [String: String] = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
        in folder: URL = URL(filePath: "/")
    ) async throws -> Result {
        try Task.checkCancellation()
        let process = try ChildProcess(
            executable: URL(filePath: program), arguments: arguments, environment: environment, workingFolder: folder, awayFromTerminal: true)
        process.closeInput()
        return try await withTaskCancellationHandler {
            var lines: [String] = []
            while let line = await process.nextLine() { lines.append(String(decoding: line, as: UTF8.self)) }
            try Task.checkCancellation()
            return Result(status: process.exit?.status, output: lines.joined(separator: "\n"), errors: process.errorTail)
        } onCancel: {
            process.terminate()
        }
    }
}
