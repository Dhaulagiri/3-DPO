import Testing

/// Two copies of the code that runs a child process once drifted apart, and a bug fixed in one
/// stayed in the other. So there is one, and nothing beside it starts or writes to a process.
@Suite struct ProcessRules {
    static let home = "ChildProcess.swift"

    @Test(arguments: ImportTable.allowed.keys.sorted())
    func onlyChildProcessStartsProcesses(module: String) throws {
        // Simple word boundaries: by the default ones "Darwin.pipe" is a single word.
        let starting = /\bposix_spawn|\bProcess\(|\bDarwin\.write\(|\bpipe\(/.wordBoundaryKind(.simple)
        let places = try AccessibilityRules.lines(of: module)
            .filter { $0.text.contains(starting) }.map(\.place)
            .filter { module != "Core" || !$0.hasPrefix("\(Self.home):") }
        #expect(places == [], "Use ChildProcess, in Sources/Core/\(Self.home), to start a process and to write to it.")
    }
}
