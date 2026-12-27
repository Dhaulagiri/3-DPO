import AgentKit
import Core
import Foundation

/// The words the app puts on what an agent does and on what the user does outside the
/// conversation. A person reads these, so sizes go through `DisplayUnits`; what an agent reads
/// is in `AgentText` and stays in millimetres.
enum Words {
    // MARK: tools

    /// A tool call in plain words: while it runs, and once it has finished.
    static func tool(_ name: String, _ input: JSONValue) -> (running: String, done: String) {
        func text(_ key: String) -> String? { input[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        let file = (text("file_path") ?? text("path")).map { ($0 as NSString).lastPathComponent } ?? "a file"
        switch name {
        case "Read": return ("Reading \(file)", "Read \(file)")
        case "Write": return ("Writing \(file)", "Wrote \(file)")
        case "Edit", "MultiEdit": return ("Editing \(file)", "Edited \(file)")
        case "Glob", "Grep":
            let pattern = text("pattern").map { " for “\($0)”" } ?? ""
            return ("Searching the files\(pattern)", "Searched the files\(pattern)")
        case "Bash":
            let command = text("command").map { ": \(shortened($0).prefix(90))" } ?? ""
            return ("Running a command\(command)", "Ran a command\(command)")
        case "TodoWrite": return ("Updating its to-do list", "Updated its to-do list")
        case "ToolSearch": return ("Looking up its tools", "Looked up its tools")
        case "WebSearch", "WebFetch": return ("Searching the web", "Searched the web")
        case "Task", "Agent": return ("Starting a helper agent", "Ran a helper agent")
        case AgentTools.qualifiedName(AgentTools.build): return ("Building the part and running the checks", "Built the part and ran the checks")
        case AgentTools.qualifiedName(AgentTools.slice): return ("Slicing for the printer", "Sliced for the printer")
        case AgentTools.qualifiedName(AgentTools.measure): return ("Measuring the model", "Measured the model")
        case AgentTools.qualifiedName(AgentTools.scale): return ("Scaling the model", "Scaled the model")
        case AgentTools.qualifiedName(AgentTools.addBase): return ("Adding a base", "Added a base")
        case AgentTools.qualifiedName(AgentTools.fitTo): return ("Making a peg for an opening", "Made a peg for an opening")
        case AgentTools.qualifiedName(AgentTools.fitTest): return ("Making the fit test piece", "Made the fit test piece")
        case AgentTools.qualifiedName(AgentTools.trace):
            let picture = text("picture").map { ($0 as NSString).lastPathComponent } ?? "the picture"
            return ("Tracing \(picture)", "Traced \(picture)")
        case AgentTools.qualifiedName(AgentTools.help):
            let topic = text("name").map { "’s \($0)" } ?? ""
            return ("Looking up build123d\(topic)", "Looked up build123d\(topic)")
        default:
            let short = name.replacing("mcp__\(AgentTools.serverName)__", with: "")
            return ("Using \(short)", "Used \(short)")
        }
    }

    // MARK: permissions

    /// What a permission card asks, in plain words. The headline comes from what would really run,
    /// never from the agent's description of it, which is only the reason.
    ///
    /// - Parameter summary: The command or the file, as the request names it.
    static func permission(_ tool: String, _ input: JSONValue?, summary: String) -> (headline: String, reason: String?, note: String?) {
        func text(_ key: String) -> String? { input?[key]?.stringValue.flatMap { $0.isEmpty ? nil : shortened($0) } }
        let reason = text("description").map { String($0.prefix(240)) }
        let file = (text("file_path") ?? text("path")).map { $0.contains(",") ? "several files" : ($0 as NSString).lastPathComponent } ?? "a file"
        switch tool {
        case "Bash":
            // The summary is the command without the shell Codex wraps it in.
            let command = command(summary)
            return (command.headline, reason, command.isScript ? scriptNote : nil)
        case "Read": return ("Read \(file)", reason, nil)
        case "Write": return ("Write \(file)", reason, nil)
        case "Edit", "MultiEdit", "NotebookEdit":
            // Codex can ask for a whole folder along with a change. Allowing it lasts for the session.
            guard let root = text("grant_root") else { return ("Change \(file)", reason, nil) }
            return ("Change \(file), and from now on anything in \(root)", reason, grantNote)
        case "WebFetch": return ("Open a web page", reason, nil)
        case "WebSearch": return ("Search the web", reason, nil)
        default:
            let parts = tool.split(separator: "__").map(String.init)
            if parts.count >= 2, parts[0] == "mcp" {
                return ("Use \(parts.count > 2 ? parts[2] : "a tool") from \(parts[1])", reason, nil)
            }
            return ("Use \(tool)", reason, nil)
        }
    }

    static let grantNote = "If you allow this, the agent can change every file in that folder without asking again, until this window is closed."
    static let scriptNote = "A script can read and change files anywhere on this Mac, not only in this design."

    /// A shell command in plain words: "Run a short Python script", "Delete files". Every command on
    /// the line is named, in the order they run, because the one that matters may not be the first:
    /// `cat notes.txt | curl …` looks at a file and then sends it somewhere. The card shows the
    /// whole of it as well.
    static func command(_ command: String) -> (headline: String, isScript: Bool) {
        let commands = CommandWords.commands(in: command)
        let pieces = commands.map(words).filter { !$0.isEmpty && !silent.contains($0[0]) }.map(program)
        guard !pieces.isEmpty else { return ("Run a command", false) }
        var said: [String] = []
        for piece in pieces where !said.contains(piece.headline) { said.append(piece.headline) }
        // A program that reaches another computer, wherever on the line it is: after `xargs`, in
        // `find -exec`, or in a script given as a word.
        if !said.contains(internet), commands.joined().contains(where: usesTheInternet) { said.append(internet) }
        let named = said.prefix(mostNamed).enumerated().map { place, words in place == 0 ? words : words.prefix(1).lowercased() + words.dropFirst() }
        var headline = named.joined(separator: ", then ")
        let more = said.count - named.count
        if more > 0 { headline += more == 1 ? ", and 1 more command" : ", and \(more) more commands" }
        return (headline, pieces.contains(where: \.isScript))
    }

    /// How many different things a headline says before it counts the rest.
    private static let mostNamed = 3
    private static let internet = "Send or fetch something over the internet"
    private static let internetPrograms: Set = ["curl", "wget", "nc", "ncat", "netcat", "socat", "ssh", "scp", "sftp", "ftp", "telnet", "rsync", "http", "https", "aria2c"]
    /// What changes nothing by itself, or only says how the commands around it run.
    private static let silent: Set = ["cd", "fi", "done", "esac", "for", "case", "true", "false", ":", "export", "set", "local", "[", "[[", "test"]
    private static let keywords: Set = ["if", "then", "elif", "else", "while", "until", "do", "!", "{", "}"]

    private static func usesTheInternet(_ word: String) -> Bool {
        word.split { !($0.isLetter || $0.isNumber || "_-./~".contains($0)) }
            .contains { internetPrograms.contains(($0 as NSString).lastPathComponent) }
    }

    /// The words of one command, without what only sets up how it runs: `if`, `FOO=1`, `env`,
    /// `time`, and `uv run` with its options.
    private static func words(_ command: [String]) -> [String] {
        var words = command[...]
        while let word = words.first, keywords.contains(word) || word.contains("=") && !word.hasPrefix("-") || ["env", "time", "exec", "command", "nohup"].contains(word) {
            words = words.dropFirst()
        }
        if words.first == "uv", words.dropFirst().first == "run" {
            words = words.dropFirst(2)
            while let word = words.first, word.hasPrefix("-") {
                words = words.dropFirst()
                if ["--with", "--python", "--project", "--directory", "--extra", "--group", "--env-file"].contains(word) { words = words.dropFirst() }
            }
        }
        return Array(words)
    }

    private static func program(_ words: [String]) -> (headline: String, isScript: Bool) {
        let name = (words[0] as NSString).lastPathComponent
        let arguments = Array(words.dropFirst())
        let plain = arguments.filter { !$0.hasPrefix("-") }
        if name.wholeMatch(of: /python[0-9.]*/) != nil {
            if let index = arguments.firstIndex(of: "-m"), index + 1 < arguments.count {
                let module = arguments[index + 1]
                return module == "pytest" ? ("Run the tests", true) : ("Run the Python module “\(module)”", true)
            }
            if let script = arguments.first(where: { $0.hasSuffix(".py") }) {
                return ("Run the Python script \((script as NSString).lastPathComponent)", true)
            }
            if arguments.isEmpty { return ("Start Python", true) }
            return ("Run a short Python script", true)
        }
        let scripts = ["node": "JavaScript", "ruby": "Ruby", "perl": "Perl", "osascript": "AppleScript", "swift": "Swift",
                       "bash": "shell", "sh": "shell", "zsh": "shell", "fish": "shell"]
        if let language = scripts[name] {
            let article = language == "AppleScript" ? "an" : "a"
            return ("Run \(article) \(language) script", true)
        }
        let installers: Set = ["pip", "pip3", "brew", "npm", "pnpm", "yarn", "gem", "cargo"]
        if installers.contains(name) || name == "uv" && plain.first.map({ ["add", "pip", "tool"].contains($0) }) == true {
            if plain.contains(where: { ["install", "add"].contains($0) }) { return ("Install software", true) }
        }
        switch name {
        case "3dpo": return ("Run the 3-DPO toolkit" + (plain.first.map { " (\($0))" } ?? ""), false)
        case "pytest": return ("Run the tests", true)
        case "rm", "rmdir", "trash", "unlink": return ("Delete files", false)
        case "mv": return ("Move or rename files", false)
        case "cp", "ditto": return ("Copy files", false)
        case "mkdir": return ("Make a folder", false)
        case "touch": return ("Make a file", false)
        case "ln": return ("Make a link to a file", false)
        case "chmod", "chown", "xattr": return ("Change a file’s permissions", false)
        case _ where internetPrograms.contains(name): return (internet, false)
        case "git": return ("Use git" + (plain.first.map { " (\($0))" } ?? ""), false)
        case "open": return ("Open something in another app", false)
        case "kill", "pkill", "killall": return ("Stop a running program", false)
        case "sudo": return ("Run a command as an administrator", true)
        case "ls", "cat", "head", "tail", "less", "grep", "rg", "find", "wc", "file", "stat", "du", "tree": return ("Look at files", false)
        case "zip", "unzip", "tar": return ("Pack or unpack an archive", false)
        case "make", "cmake", "swiftc", "clang", "gcc", "cc", "xcodebuild": return ("Build a program", true)
        default: return ("Run the program “\(name)”", false)
        }
    }

    /// Why a tool failed, from what the agent was told: the first line that says anything.
    static func reason(_ detail: String) -> String? {
        detail.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            .map { String(shortened($0).prefix(240)) }
    }

    /// The home folder as `~`. Conversations are stored in documents, which get shared.
    static func shortened(_ text: String) -> String {
        text.replacing(FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
    }

    /// The agent was asked to stop and went on, or said nothing at all.
    static func didNotStop(_ agent: AgentKind) -> String {
        "\(agent.displayName) did not stop when asked, so 3-DPO closed it. It starts again with your next request."
    }

    // MARK: imported models

    /// The agent changed a setting that is the user's, so the conversation says so.
    static func supports(_ supports: Supports, by agent: AgentKind) -> String {
        switch supports {
        case .off: "\(agent.displayName) turned supports off for this design."
        case .tree, .normal: "\(agent.displayName) turned on \(supports.rawValue) supports for this design."
        }
    }

    static func quality(_ quality: PrintQuality, by agent: AgentKind) -> String {
        "\(agent.displayName) set Print Quality to \(quality.title) for this design."
    }

    /// What the user has to know about a project's print settings before it is sliced, if anything.
    static func project(_ project: ProjectInfo) -> String? {
        var said: [String] = []
        if project.plates.count > 1 {
            said.append("This project has \(project.plates.count) plates, and plate 1 is open. To print another, choose it under Plate in the Design tab.")
        }
        if project.layerCommands > 0 {
            said.append("This project includes printer commands its designer added at certain layers, such as a pause, a change of filament or G-code of their own. 3-DPO has not checked what they do. Nothing is sliced until you choose, in the Design tab under Print Settings: the designer’s settings with these commands, or the shape alone with the app’s own settings.")
        }
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    /// A plate as the iteration it makes is called.
    static func plate(_ plate: Int, of plates: [ProjectPlate]) -> String {
        guard let name = plates.first(where: { $0.index == plate })?.name, !name.isEmpty else { return "Plate \(plate)" }
        return "Plate \(plate): \(name)"
    }

    /// The toolkit's reason without the name of the error it came in: "DesignError: The part would be…".
    static func reason(_ message: String) -> String {
        message.replacing(#/^[A-Za-z_.]+Error: /#, with: "")
    }

    /// What Undo is called after a change made with the model's own controls.
    static func action(_ operation: MeshOperation) -> String {
        switch operation {
        case .measure: "Measure Model"
        case .scale: "Resize"
        case .addBase: "Add Base"
        case .fitTo: "Make Peg"
        }
    }

    // MARK: a design's name

    private static let lead: Set<String> = [
        "a", "an", "the", "some", "please", "make", "create", "design", "build", "model", "draw", "print", "i", "i'd",
        "i’d", "we", "need", "want", "would", "like", "me", "us", "can", "could", "you", "to", "have", "give", "my", "new",
    ]
    private static let joiners: Set<String> = [
        "for", "with", "that", "which", "to", "of", "and", "onto", "on", "at", "in", "from", "about", "holds", "holding",
        "using", "so", "where", "has", "having", "by", "whose", "is", "are", "into", "under", "over", "x", "×", "straight",
    ]

    /// A name for a design from the first thing asked for: "A small-parts tray, 100 x 60 x 25 mm,
    /// with three compartments." gives "Small-Parts Tray". `nil` when the prompt names nothing.
    static func title(from prompt: String) -> String? {
        var words = prompt.split(whereSeparator: \.isWhitespace).map(String.init)[...]
        while let first = words.first, lead.contains(first.lowercased().trimmingCharacters(in: .punctuationCharacters)) { words = words.dropFirst() }
        var kept: [String] = []
        for word in words.prefix(5) {
            let bare = word.trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "-")))
            if bare.isEmpty || bare.contains(where: \.isNumber) || joiners.contains(bare.lowercased()) { break }
            kept.append(bare.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-"))
            if let last = word.last, ",.;:!?".contains(last) { break }
        }
        let title = kept.joined(separator: " ")
        return title.isEmpty ? nil : String(title.prefix(40))
    }

    // MARK: parameter changes

    /// One change as the user reads it, in their units, with the unit said so that the text is
    /// still true if they change the setting later: "WALL 0.063 → 0.079 in", "DIVIDERS 2 → 3".
    static func change(_ parameter: Parameter, to value: ParameterValue, in units: DisplayUnits, locale: Locale = .current) -> String {
        func shown(_ value: ParameterValue) -> String {
            switch value {
            case .number(let number): parameter.isLength ? units.lengthNumber(millimetres: number, locale: locale) : plain(number)
            case .flag(let flag): flag ? "on" : "off"
            case .text(let text): "“\(text)”"
            case .tuple(let numbers): "(" + numbers.map(plain).joined(separator: ", ") + ")"
            }
        }
        let unit: String = switch parameter.kind {
        case .length where parameter.isLength: " \(units.lengthSymbol)"
        case .angle: "°"
        default: parameter.unit == "%" ? "%" : ""
        }
        return "\(parameter.name) \(shown(parameter.value)) → \(shown(value))\(unit)"
    }

    /// "Change WALL", or "Change 2 Parameters": what Undo is called in the Edit menu.
    static func changeAction(_ names: [String]) -> String {
        names.count == 1 ? "Change \(names[0])" : "Change \(names.count) Parameters"
    }

    /// "Change Color of Lid": what Undo is called after another colour or filament for one body.
    static func colourAction(_ change: ColourChange) -> String {
        "Change \(change.isColour ? "Color" : "Filament") of \(change.label.prefix(1).uppercased() + change.label.dropFirst())"
    }

    static func plain(_ number: Double) -> String {
        number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(format: "%g", number)
    }
}

extension Parameter {
    /// A number in millimetres, which the user reads in their own units.
    var isLength: Bool { kind == .length && (unit == nil || unit == "mm") }
}

/// What the app writes for an agent to read: tool reports and the notes added to a prompt.
/// Everything here is in millimetres, as the code is.
enum AgentText {
    static func value(_ value: ParameterValue) -> String {
        switch value {
        case .number(let number): Words.plain(number)
        case .flag(let flag): flag ? "True" : "False"
        case .text(let text): "\"\(text)\""
        case .tuple(let numbers): "(" + numbers.map(Words.plain).joined(separator: ", ") + ")"
        }
    }

    /// The build tool's answer, laid out like the command line's.
    static func report(_ report: BuildReport, name: String, folder: WorkingFolder) -> String {
        let size = report.size.map(Words.plain).joined(separator: " x ")
        var lines = ["\(name): \(size) mm, \(Words.plain(report.volume.rounded())) mm3, \(report.triangles) triangles"]
        for check in report.checks {
            let mark = switch check.status {
            case .ok: "ok  "
            case .warn, .stale: "WARN"
            case .fail: "FAIL"
            }
            lines.append("  \(mark)  \(check.name): \(check.detail)")
        }
        for body in report.bodies {
            let filament = report.filaments.first { $0.slot == body.slot }?.name ?? "no filament"
            lines.append("  body:    \(body.label), \(body.colour ?? "no colour"), \(filament) (slot \(body.slot))\(share(of: body, report.colourCost))")
        }
        if let preview = report.preview {
            let path = preview.path.replacing(folder.url.path + "/", with: "./")
            lines.append("  preview: \(path) (open it with Read and compare it with the request)")
        }
        lines.append("The app now shows this part to the user.")
        return lines.joined(separator: "\n")
    }

    /// What a body's colour costs: ", 24 of the 26 changes of filament, in 23 layers from 13.32 to 18.05 mm up".
    private static func share(of body: DesignBody, _ cost: ColourCost?) -> String {
        guard let cost, cost.changes > 0, let piece = cost.bodies.first(where: { $0.label == body.label }) else { return "" }
        let place = "in \(piece.layers) layers from \(Words.plain(piece.low)) to \(Words.plain(piece.high)) mm up"
        if body.label == cost.main { return ", the main colour, \(place)" }
        return ", \(piece.changes) of the \(cost.changes) changes of filament, \(place)"
    }

    static func failure(_ failure: BuildFailure) -> String {
        "error: \(failure.message)" + (failure.trace.map { "\n\($0)" } ?? "")
    }

    static func sliced(_ summary: SliceSummary) -> String {
        var lines = [
            "sliced for \(summary.presets.machine), \(summary.presets.plate)",
            "  process:  \(summary.presets.process)",
            "  quality:  \(summary.quality?.rawValue ?? "as the designer set it")",
            "  supports: \((summary.supports ?? .off).rawValue)",
            "  time:     \(summary.timeText)",
            summary.beds.map { "  beds:     \($0), each a print of its own; the figures are for all of them" }
                ?? "  copies:   \(summary.copies ?? 1)\(summary.othersText.map { ", \($0)" } ?? "")",
            "  filament: \(String(format: "%.1f g (%.2f m)", summary.grams, summary.metres)), \(summary.layers) layers",
        ]
        if summary.bodies?.isEmpty == false {
            func grams(_ value: Double?) -> String { String(format: "%.1f g", value ?? 0) }
            for used in summary.filaments {
                lines.append("    slot \(used.slot): \(used.name), \(used.colour ?? "no colour"), \(grams(used.grams)), \(grams(used.wastedGrams)) of it wasted")
            }
            let changes = summary.filamentChanges ?? 0
            let (counted, them) = changes == 1 ? ("1 change", "it") : ("\(changes) changes", "them")
            lines.append("  changes:  \(counted) of filament, \(grams(summary.wastedGrams)) wasted on \(them)")
        }
        if !summary.warning.isEmpty { lines.append("  WARN      \(summary.warning)") }
        lines.append("The app shows the print time and filament to the user.")
        return lines.joined(separator: "\n")
    }

    static func measured(_ measurement: MeshMeasurement) -> String {
        func size(_ numbers: [Double], _ joint: String) -> String { numbers.map(number).joined(separator: joint) }
        func number(_ value: Double) -> String { String(format: "%.2f", value) }
        var lines = [
            "size: \(size(measurement.size, " x ")) mm",
            "volume: \(number(measurement.volume)) mm3, \(measurement.triangles) triangles, \(measurement.bodies) separate bodies",
            "flat area on the bed: \(number(measurement.flatBottomArea)) mm2",
        ]
        if measurement.openings.isEmpty { lines.append("circular openings: none found") }
        for (index, opening) in measurement.openings.enumerated() {
            lines.append("opening \(index): \(number(opening.diameter)) mm across, along \(opening.axis), centre (\(size(opening.centre, ", "))) mm")
        }
        return lines.joined(separator: "\n")
    }

    /// The pins of a request, as they follow the person's own words. The numbers are the ones the
    /// person sees, so that "pin 2" in those words is the block that begins "Pin 2".
    ///
    /// - Parameters:
    ///   - picture: Where the agent finds a picture of the part with the pins on it.
    ///   - front: The side the design marks as its front, by which the engine names the sides too.
    static func pins(_ pins: [(pin: Pin, spot: SpotReference)], picture: String?, front: PartSide?) -> String {
        let what = pins.count == 1
            ? "The user put a numbered pin on the part in the 3D view, with a note."
            : "The user put \(pins.count) numbered pins on the part in the 3D view, each with a note."
        let front = front ?? .usualFront
        var parts = ["\(what) Positions and distances are in millimetres, in the design’s own coordinates: left is \(front.left.rawValue), right \(front.right.rawValue), front \(front.rawValue), back \(front.back.rawValue), bottom -Z and top +Z."]
        for (pin, spot) in pins {
            parts.append("Pin \(pin.number)\nNote: \(pin.line.isEmpty ? "(none)" : pin.line)\n\(spot.description)")
        }
        if let picture { parts.append("The picture \(picture) shows the part with the pins on it, from as many sides as it takes to see them all. Open it before you change anything.") }
        return parts.joined(separator: "\n\n")
    }

    static let coloursPrefix = "The user chose what the bodies are printed in with the app’s controls:"

    /// The user's choices for the bodies as they are now, and the colour of a part in one piece. They
    /// are in `printer.toml`, so the code does not say them.
    static func colours(_ bodies: [String: BodyChoice], part: String? = nil) -> String {
        let chosen = bodies.sorted { $0.key < $1.key }.map { "“\($0.key)” in \([$0.value.colour, $0.value.filament].compactMap(\.self).joined(separator: ", "))" }
        let whole = part.map { " A part in one piece is printed in \($0)." } ?? ""
        return "\(coloursPrefix) \(chosen.isEmpty ? "each as the code says" : chosen.joined(separator: "; ")).\(whole) printer.toml has this, and it goes before the code."
    }

    static let copiesPrefix = "The user chose how many to print:"

    /// The app lays the copies out, and an agent that adds them to the code would print them twice.
    static func copies(_ count: Int) -> String {
        "\(copiesPrefix) \(count == 1 ? "1 copy" : "\(count) copies, which the app lays out on the bed") of the design. The code stays one object, so do not add copies to it."
    }

    static let printedWithPrefix = "Printed on the same bed as this design:"

    /// The agent goes on editing this design only, and is told what else shares the bed with it.
    static func printedWith(_ added: [AddedDesign]) -> String {
        guard !added.isEmpty else { return "\(printedWithPrefix) nothing else now. The print is of this design alone." }
        let list = added.map { "\($0.countText) (\($0.size.map(plainSize).joined(separator: " x ")) mm each)" }.joined(separator: "; ")
        return "\(printedWithPrefix) \(list). These are other saved designs the user added in the app. They are not in this design’s code and you cannot change them, so do not add them to it. They are printed with this design’s printer, plate, print quality and supports, each in its own colors, and the print time and filament of a slice are for everything on the bed."
    }

    static let splitPrefix = "How the object is printed:"

    /// The agent goes on editing the whole object: the app cuts it, and puts the pegs in.
    static func split(_ choice: SplitChoice?) -> String {
        guard let choice else { return "\(splitPrefix) in one piece again. It has to fit the printer whole." }
        return "\(splitPrefix) the user has the app cut it into pieces that fit the printer, straight through at \(cuts(choice.cuts)). The app also adds loose pegs, and holes for them, to line the pieces up. The design’s code stays the whole object, which can be bigger than the printer, so do not cut it or add pegs in the code. After every build the app cuts it again in the same places. Only the user can change the cuts, under Pieces in the Design tab."
    }

    private static func cuts(_ cuts: [SplitCut]) -> String {
        cuts.map { "\($0.axis.rawValue) = \(plainSize($0.at)) mm" }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }

    /// What a build comes to in pieces, for the build tool's answer.
    static func pieces(_ layout: SplitLayout?, problem: String?) -> String {
        if let problem { return "  pieces:  not printable as they are cut: \(problem) Tell the user, who can move the cuts or have new ones chosen in the app." }
        guard let layout else { return "  pieces:  not cut, because the object fails its checks" }
        var lines = ["  pieces:  \(layout.pieces.count) on \(layout.beds) \(layout.beds == 1 ? "bed" : "beds"), cut by the app at \(cuts(layout.cuts))"]
        lines += layout.pieces.map { "    \($0.number): \($0.name), \($0.size.map(plainSize).joined(separator: " x ")) mm" }
        lines += layout.notes.map { "    note: \($0)" }
        return lines.joined(separator: "\n")
    }

    static let tooBig = "note: the object is as you made it, and too big for the printer in one piece. If the user wants it this big, leave the code as it is and tell them to press Split into Pieces in the Design tab: the app then cuts it into pieces that fit, with pegs to line them up. Do not cut it in the code. If they did not ask for this size, make it smaller."

    private static func plainSize(_ value: Double) -> String { String(format: "%g", (value * 10).rounded() / 10) }

    static let qualityPrefix = "The print quality of the design is now"

    static func quality(_ choice: QualityChoice) -> String {
        "\(qualityPrefix) \(choice.quality.title)" + (choice.isTheUsers ? ", which the user chose. Leave it unless they ask you for another." : ".")
    }

    static let movedPrefix = "The user moved the design through its history:"

    /// Going back, undo and redo change the code under the agent.
    static func moved(to number: Int, path: String) -> String {
        "\(movedPrefix) \(path) now holds iteration \(number). Read it again before you change it."
    }

    /// What the user reads sizes in, said to an agent whose instructions were written before a change.
    static func units(_ units: DisplayUnits) -> String {
        let name = units == .imperial ? "inches" : "millimetres"
        return "The user now reads sizes in \(name): give sizes to the user in \(name), and take a size they give without a unit as \(name). The code and the tools stay in millimetres."
    }
}
