// The helper an agent launches as its tool server. It offers the tools in `Core.AgentTools`
// and relays each call to the running app over a private channel.

import Core
import Foundation

/// A tool server on standard input and output, one JSON-RPC message per line, with only the part
/// of the Model Context Protocol that offering tools needs. It does no work itself: every tool
/// call goes to the app over `AppChannel`.
///
/// It ends when its input does, so it does not outlive the agent, whatever is still in progress.
public enum ToolRelay {
    /// The helper's entry point. The one argument is the channel's folder, from `ToolRelayCommand`.
    public static func run(arguments: [String]) -> Never {
        guard arguments.count == 2 else {
            FileHandle.standardError.write(Data("usage: \(ToolRelayCommand.executableName) <channel folder>\nThe 3-DPO app starts this.\n".utf8))
            exit(EX_USAGE)
        }
        let server = RelayServer(channel: AppChannel(folder: URL(filePath: arguments[1]))) { line in
            FileHandle.standardOutput.write(line)
        }
        while let line = readLine(strippingNewline: true) { server.receive(Data(line.utf8)) }
        exit(EXIT_SUCCESS)
    }
}
