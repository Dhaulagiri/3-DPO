import Darwin
import Foundation

/// Why a command an agent asks to run is refused without asking the user.
///
/// Only the app hands a file to Bambu Connect, and only when the user presses the button. A card
/// with Allow on it would let one careless click get round that, so these commands get no card.
///
/// This will never be perfect. It reads the command's words the way a shell would, but a shell can
/// build a command in more ways than can be read here, and a script in a file can do anything
/// without its name showing it. It is one layer, beside the agent's own sandbox and the fact that
/// the real link opener exists only in the app. Where it is in doubt it refuses: a command refused
/// for nothing costs the agent another try.
enum CommandRefusal: Equatable, Sendable, CaseIterable {
    /// The toolkit's `send`, in any spelling, with `--dry-run` or without.
    case send
    /// `open` and the other ways to open a link, a file or an app.
    case opener
    /// The command mentions a link that Bambu Connect or Bambu Studio answers to.
    case bambuLink
    /// Bambu Connect or Bambu Studio, started by name or path.
    case bambuApp
    /// Commands inside commands, deeper than anything written in good faith.
    case tooDeep

    /// `nil` for a command that may be asked about in the ordinary way.
    init?(command: String) {
        var reader = CommandReader()
        guard let refusal = reader.refusal(inShell: command, depth: 0) else { return nil }
        self = refusal
    }

    /// Read by the user in the conversation, and by the agent where it can be told why.
    var message: String {
        let why = switch self {
        case .send: "only the app hands a file to Bambu Connect, when the user presses the button for it."
        case .opener: "an agent may not open links, files or apps on this Mac."
        case .bambuLink: "it mentions a link that opens Bambu Connect or Bambu Studio."
        case .bambuApp: "an agent may not start Bambu Connect or Bambu Studio."
        case .tooDeep: "it is too tangled to tell what it would do."
        }
        return "3-DPO refused this command and did not run it: \(why)"
    }
}

/// The commands on a command line, for saying in plain words what it would do. What may run at all
/// is `CommandRefusal`'s to say.
public enum CommandWords {
    private static let deepest = 4

    /// Each command as its words without their quoting, in the order they run: what stands in
    /// `$(…)` first, then the commands that `;`, `&&`, `|`, `&` and new lines keep apart. The lines
    /// of a here-document are a command's input and are left out.
    public static func commands(in command: String) -> [[String]] {
        commands(in: command, depth: 0)
    }

    private static func commands(in command: String, depth: Int) -> [[String]] {
        let line = ShellLine(command)
        let inner = depth < deepest ? line.substitutions.flatMap { commands(in: $0, depth: depth + 1) } : []
        return inner + line.commands
    }
}

/// Looks for a refused command in a command line and in whatever it wraps.
private struct CommandReader {
    private static let deepest = 8
    private static let links = ["bambu-connect:", "bambustudioopen:"]
    private static let openers: Set = ["open", "osascript", "xdg-open", "automator", "shortcuts"]
    private static let bambuPrograms: Set = ["bambustudio", "bambu-studio", "bambu studio", "bambuconnect", "bambu-connect", "bambu connect"]
    private static let shells: Set = ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish", "su"]
    /// Programs that take code as an argument or on their input. Version numbers are left off.
    private static let interpreters: Set = ["python", "pythonw", "ipython", "pypy", "node", "deno", "bun", "ruby", "perl", "php", "swift", "awk", "gawk"]
    /// Programs that run the command that follows them.
    private static let wrappers: Set = [
        "env", "sudo", "doas", "nohup", "time", "gtime", "timeout", "gtimeout", "nice", "stdbuf", "command", "builtin", "exec",
        "noglob", "nocorrect", "xargs", "caffeinate", "arch", "script", "watch", "launchctl", "uv", "uvx", "npx", "bunx", "setsid", "coproc",
    ]
    /// Words of a wrapper's own that come before the command it runs.
    private static let wrapperVerbs: Set = ["run", "tool", "asuser", "bsexec", "submit"]
    private static let keywords: Set = ["if", "then", "elif", "else", "while", "until", "do", "!", "{", "}"]
    /// Signs in a piece of code that it runs other programs.
    private static let runners = ["subprocess", "system", "popen", "spawn", "exec", "child_process", "`", "%x"]

    /// Every text already looked at, so that wrapping cannot multiply the work.
    private var seen: Set<String> = []

    // MARK: a command line

    mutating func refusal(inShell text: String, depth: Int) -> CommandRefusal? {
        if Self.mentionsLink(text) { return .bambuLink }
        guard depth <= Self.deepest else { return .tooDeep }
        guard seen.insert(text).inserted else { return nil }

        let line = ShellLine(text)
        for inner in line.substitutions {
            if let found = refusal(inShell: inner, depth: depth + 1) { return found }
        }

        // `X=open; $X …`: what a variable was set to anywhere on the line stands in for it.
        var variables: [String: String] = [:]
        for word in line.commands.joined() {
            if let (name, value) = Self.assignment(word) { variables[name] = value }
        }
        let commands = line.commands.map { $0.map { Self.expand($0, variables) } }
        for command in commands {
            if let found = refusal(ofCommand: command, depth: depth) { return found }
        }

        // `echo open … | sh`, and a here-document that is fed to a shell or an interpreter or
        // written to a file that one then runs.
        let programs = Set(commands.joined().map(Self.programName))
        if !programs.isDisjoint(with: Self.shells) {
            let printed = commands.filter { ["echo", "printf"].contains(Self.programName($0.first ?? "")) }.map { $0.dropFirst().joined(separator: " ") }
            for script in line.documents + printed {
                if let found = refusal(inShell: script, depth: depth + 1) { return found }
            }
        }
        if !programs.isDisjoint(with: Self.interpreters) {
            for code in line.documents {
                if let found = refusal(inCode: code, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    /// One command: a program and its arguments, with the quoting gone.
    private mutating func refusal(ofCommand words: [String], depth: Int) -> CommandRefusal? {
        if Self.mentionsLink(words.joined(separator: " ")) { return .bambuLink }
        if Self.isSend(words) { return .send }

        var words = words[...]
        while let first = words.first, Self.keywords.contains(first) || Self.assignment(first) != nil { words = words.dropFirst() }
        if words.first == "function" { return refusal(ofCommand: Array(words.dropFirst(2)), depth: depth) }
        guard let program = words.first, !program.isEmpty else { return nil }
        let arguments = Array(words.dropFirst())
        let path = program.lowercased()
        let name = Self.programName(program)

        if Self.bambuPrograms.contains(name) || ["bambustudio.app/", "bambu studio.app/", "bambu connect.app/"].contains(where: path.contains) { return .bambuApp }
        if Self.openers.contains(name) || Self.isPattern(name, for: Self.openers) { return .opener }
        // An app's own program, other than the one inside Python's framework.
        if path.contains(".app/contents/macos/"), !Self.interpreters.contains(name) { return .opener }

        // A variable or a quoted string that holds a whole command.
        if program.contains(where: \.isWhitespace), let found = refusal(inShell: program, depth: depth + 1) { return found }

        if Self.shells.contains(name) || name == "trap" {
            for argument in arguments {
                if let found = refusal(inShell: argument, depth: depth + 1) { return found }
            }
        }
        if name == "eval" { return refusal(inShell: arguments.joined(separator: " "), depth: depth + 1) }
        if name == "alias" {
            for case let (_, value)? in arguments.map(Self.assignment) {
                if let found = refusal(inShell: value, depth: depth + 1) { return found }
            }
        }
        if Self.interpreters.contains(name) || name == "uv" {
            // `-m webbrowser`, `-mwebbrowser`, or the module's own file
            if arguments.contains(where: { $0 == "webbrowser" || $0.hasSuffix("/webbrowser.py") || ($0.hasPrefix("-") && $0.hasSuffix("mwebbrowser")) }) { return .opener }
            for argument in arguments {
                if let found = refusal(inCode: argument, depth: depth + 1) { return found }
            }
        }
        if name == "find" {
            for (place, argument) in arguments.enumerated() where ["-exec", "-execdir", "-ok", "-okdir"].contains(argument) {
                if let found = refusal(ofCommand: Array(arguments[(place + 1)...]), depth: depth) { return found }
            }
        }
        if Self.wrappers.contains(name) { return refusal(wrappedIn: arguments, depth: depth) }
        return nil
    }

    /// The command after a wrapper such as `env` or `timeout`. A word after an option may be the
    /// option's value or the command itself, so both readings are looked at.
    private mutating func refusal(wrappedIn arguments: [String], depth: Int) -> CommandRefusal? {
        guard depth <= Self.deepest else { return .tooDeep }
        var afterOption = false
        for (place, word) in arguments.enumerated() {
            if word.hasPrefix("-") {
                // `env -S'open …'` and `--split-string=open …` hold a command themselves
                if word.contains(where: \.isWhitespace) {
                    let held = word.hasPrefix("--") ? String(word.drop { $0 != "=" }.dropFirst()) : String(word.dropFirst(2))
                    if let found = refusal(inShell: held, depth: depth + 1) { return found }
                }
                afterOption = true
                continue
            }
            if Self.assignment(word) != nil || Self.wrapperVerbs.contains(word) || word.first?.isNumber == true && !word.lowercased().hasPrefix("3dpo") {
                afterOption = false
                continue
            }
            if let found = refusal(ofCommand: Array(arguments[place...]), depth: depth + 1) { return found }
            guard afterOption else { return nil }
            afterOption = false
        }
        return nil
    }

    // MARK: code

    /// A piece of Python, or another language, given on the command line. `open(…)` there reads a
    /// file and is fine; what matters is a module that opens links, or a string run as a command.
    private mutating func refusal(inCode code: String, depth: Int) -> CommandRefusal? {
        if Self.mentionsLink(code) { return .bambuLink }
        let lowered = code.lowercased()
        let names = Set(lowered.split { !($0.isLetter || $0.isNumber || $0 == "_") })
        if names.contains("webbrowser") || names.contains("nsworkspace") { return .opener }
        if names.contains("threedpo"), !names.isDisjoint(with: ["send", "cmd_send", "hand_off", "import_url"]) { return .send }
        guard Self.runners.contains(where: lowered.contains) else { return nil }
        let strings = Self.strings(in: code)
        // One by one for `system("open x")`, and together for `run(["3dpo", "send"])`.
        for text in strings + [strings.joined(separator: " ")] {
            if let found = refusal(inShell: text, depth: depth + 1) { return found }
        }
        return nil
    }

    /// What stands between quotation marks in a piece of code.
    private static func strings(in code: String) -> [String] {
        var strings: [String] = []
        var current: String?
        var mark: Character = "\""
        var escaped = false
        for character in code {
            if let text = current {
                if escaped {
                    current = text + String(character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == mark {
                    strings.append(text)
                    current = nil
                } else {
                    current = text + String(character)
                }
            } else if "\"'`".contains(character) {
                mark = character
                current = ""
            }
        }
        return (strings + [current].compactMap(\.self)).filter { !$0.isEmpty }
    }

    // MARK: words

    private static func mentionsLink(_ text: String) -> Bool {
        let text = text.lowercased()
        return links.contains { text.contains($0) }
    }

    /// The toolkit, by its command, module or file, with `send` somewhere after it.
    private static func isSend(_ words: [String]) -> Bool {
        guard let toolkit = words.firstIndex(where: { programName($0) == "3dpo" || $0.lowercased().contains("threedpo") }) else { return false }
        return words[toolkit...].dropFirst().contains { $0.lowercased() == "send" }
    }

    /// The last part of a path in lower case, as the Mac's file system does not mind the case, and
    /// without the version in a name such as `python3.13`.
    private static func programName(_ word: String) -> String {
        let name = (word.split(separator: "/").last.map(String.init) ?? "").lowercased()
        let bare = String(name.reversed().drop { $0.isNumber || $0 == "." }.reversed())
        return interpreters.contains(bare) ? bare : name
    }

    /// `/usr/bin/ope?`
    private static func isPattern(_ name: String, for programs: Set<String>) -> Bool {
        guard name.contains(where: { "*?[".contains($0) }), name.contains(where: \.isLetter) else { return false }
        return programs.contains { fnmatch(name, $0, 0) == 0 }
    }

    /// `NAME=value`
    private static func assignment(_ word: String) -> (name: String, value: String)? {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex, word.first?.isNumber == false else { return nil }
        let name = word[..<equals]
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return nil }
        return (String(name), String(word[word.index(after: equals)...]))
    }

    private static func expand(_ word: String, _ variables: [String: String]) -> String {
        guard word.contains("$"), !variables.isEmpty else { return word }
        var out = ""
        var rest = word[...]
        while let dollar = rest.firstIndex(of: "$") {
            out += rest[..<dollar]
            let after = rest[rest.index(after: dollar)...]
            let braced = after.first == "{"
            let name = (braced ? after.dropFirst() : after).prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            let end = rest[name.endIndex...]
            if let value = variables[String(name)], !braced || end.first == "}" {
                out += value
                rest = braced ? end.dropFirst() : end
            } else {
                out += "$"
                rest = after
            }
        }
        return out + rest
    }
}

/// A command line taken apart the way a shell does it, as far as it matters here: the commands on
/// it, each as its words without their quoting, and the texts that are run or read apart from them.
private struct ShellLine {
    private(set) var commands: [[String]] = []
    /// What stands in `$(…)` and in backticks.
    private(set) var substitutions: [String] = []
    /// The here-documents.
    private(set) var documents: [String] = []

    private enum Role { case word, redirect, documentEnd }

    private let text: [Unicode.Scalar]
    private var place = 0
    private var command: [String] = []
    /// The word being read, or `nil` between words.
    private var word: String?
    private var wordIsQuoted = false
    private var role = Role.word
    /// The here-documents that begin after this line.
    private var awaited: [(end: String, isQuoted: Bool)] = []

    init(_ text: String) {
        self.text = Array(text.unicodeScalars)
        read()
    }

    private func ahead(_ distance: Int = 1) -> Unicode.Scalar? {
        place + distance < text.count ? text[place + distance] : nil
    }

    private mutating func add(_ scalar: Unicode.Scalar) {
        word = word ?? ""
        word?.unicodeScalars.append(scalar)
    }

    private mutating func read() {
        while place < text.count {
            let scalar = text[place]
            switch scalar {
            case "\\":
                // At the end of a line it joins the next one on.
                if let next = ahead(), next != "\n" { add(next) }
                place += 2
            case "'":
                readSingleQuotes()
            case "\"":
                readDoubleQuotes()
            case "$" where ahead() == "'" || ahead() == "\"":
                place += 1
            case "$" where ahead() == "(", "`":
                readSubstitution()
            case "#" where word == nil:
                while place < text.count, text[place] != "\n" { place += 1 }
            case " ", "\t", "\r":
                endWord()
                place += 1
            case "\n":
                endCommand()
                place += 1
                readDocuments()
            case ";", "|", "&", ")":
                endCommand()
                place += 1
            case "(":
                // `name(` defines a function in a shell and calls one in Python; it runs no program.
                if word != nil { add(scalar) }
                endCommand()
                place += 1
            case "<", ">":
                readRedirect()
            default:
                add(scalar)
                place += 1
            }
        }
        endCommand()
    }

    private mutating func endWord() {
        guard let word else { return }
        switch role {
        case .word: command.append(word)
        case .redirect: break
        case .documentEnd: awaited.append((word, wordIsQuoted))
        }
        (self.word, wordIsQuoted, role) = (nil, false, .word)
    }

    private mutating func endCommand() {
        endWord()
        role = .word
        if !command.isEmpty { commands.append(command) }
        command = []
    }

    private mutating func readSingleQuotes() {
        word = word ?? ""
        wordIsQuoted = true
        place += 1
        while place < text.count, text[place] != "'" {
            add(text[place])
            place += 1
        }
        place += 1
    }

    private mutating func readDoubleQuotes() {
        word = word ?? ""
        wordIsQuoted = true
        place += 1
        while place < text.count, text[place] != "\"" {
            if text[place] == "\\", let next = ahead() {
                if !"$`\"\\\n".unicodeScalars.contains(next) { add("\\") }
                if next != "\n" { add(next) }
                place += 2
            } else if text[place] == "`" || (text[place] == "$" && ahead() == "(") {
                readSubstitution()
            } else {
                add(text[place])
                place += 1
            }
        }
        place += 1
    }

    /// `$(…)` or backticks. The last word inside stands in for the result, which is right for
    /// `$(which open)` and `$(echo send)`.
    private mutating func readSubstitution() {
        var inner = String.UnicodeScalarView()
        if text[place] == "`" {
            place += 1
            while place < text.count, text[place] != "`" {
                if text[place] == "\\", ahead() != nil { place += 1 }
                inner.append(text[place])
                place += 1
            }
        } else {
            place += 2
            var depth = 1
            var quote: Unicode.Scalar?
            while place < text.count {
                let scalar = text[place]
                if scalar == "\\", quote != "'", let next = ahead() {
                    inner.append(scalar)
                    inner.append(next)
                    place += 2
                    continue
                }
                if let open = quote {
                    if scalar == open { quote = nil }
                } else if scalar == "'" || scalar == "\"" {
                    quote = scalar
                } else if scalar == "(" {
                    depth += 1
                } else if scalar == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                inner.append(scalar)
                place += 1
            }
        }
        place += 1
        let command = String(inner)
        substitutions.append(command)
        let last = command.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        word = (word ?? "") + last.trimmingCharacters(in: CharacterSet(charactersIn: "'\"()`;"))
    }

    private mutating func readRedirect() {
        // The `2` of `2>file` is not a word of the command.
        if let number = word, !number.isEmpty, number.allSatisfy(\.isNumber) { word = nil }
        endWord()
        if text[place] == "<", ahead() == "<" {
            if ahead(2) == "<" {
                // `<<<`: what follows is the program's input, so it is kept as if it were an argument
                place += 3
                return
            }
            role = .documentEnd
            place += ahead(2) == "-" ? 3 : 2
            return
        }
        role = .redirect
        place += 1
        while place < text.count, [">", "<", "&", "|"].contains(text[place]) { place += 1 }
    }

    private mutating func readDocuments() {
        for (end, isQuoted) in awaited {
            var lines: [String] = []
            while place < text.count {
                var line = String.UnicodeScalarView()
                while place < text.count, text[place] != "\n" {
                    line.append(text[place])
                    place += 1
                }
                place += 1
                let read = String(line)
                if read.trimmingCharacters(in: .whitespaces) == end { break }
                lines.append(read)
            }
            let document = lines.joined(separator: "\n")
            documents.append(document)
            // Unless its end mark is quoted, the shell runs what stands in `$(…)` in the document.
            if !isQuoted { substitutions += ShellLine(scanning: document).substitutions }
        }
        awaited = []
    }

    /// Reads only the substitutions of a text in which quotes mean nothing.
    private init(scanning document: String) {
        text = Array(document.unicodeScalars)
        while place < text.count {
            if text[place] == "\\" {
                place += 2
            } else if text[place] == "`" || (text[place] == "$" && ahead() == "(") {
                readSubstitution()
            } else {
                place += 1
            }
        }
    }
}
