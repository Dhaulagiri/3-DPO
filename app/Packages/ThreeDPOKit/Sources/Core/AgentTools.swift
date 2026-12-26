import Foundation

// The tools the app offers an agent. The app owns build and slice: an agent never slices in a
// shell, and a tool call is how the app learns that the part changed.

/// One tool as the agent sees it.
public struct AgentTool: Sendable, Equatable {
    public var name: String
    public var description: String
    /// A JSON Schema object for the tool's arguments.
    public var inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

public enum AgentTools {
    /// The tool server's name. An agent sees the tools as `mcp__3dpo__3dpo_build` and so on.
    public static let serverName = "3dpo"

    public static let build = AgentTool(
        name: "3dpo_build",
        description: "Build the design in this folder through the app: export STEP and STL, run 3-DPO's checks, "
            + "draw out/preview.png, and show the part to the user. Returns the check report and the preview path, "
            + "and for a design in several colours which body causes how many changes of filament. "
            + "colour, #RRGGBB, is what a part in one piece is printed in: give it only when the user asks for a colour "
            + "for such a part, and use the colour of a filament loaded in their printer where one is close.",
        inputSchema: ["type": "object", "properties": ["colour": ["type": "string", "pattern": "^#[0-9A-Fa-f]{6}$"]]])

    public static let slice = AgentTool(
        name: "3dpo_slice",
        description: "Build, then slice the design for the user's printer. Returns print time and filament, "
            + "and for a design in several colours what each filament uses, how often it changes and what the changes waste. "
            + "supports changes the design's own setting, which the user also has in the window: give it only when the "
            + "user has asked for supports or for none, and otherwise leave it out. "
            + "quality is the design's print quality, also the user's to change: you may choose it when the part calls for it, "
            + "such as strong for a hook that takes load, and then tell the user why. What the user chose stays, "
            + "unless they have asked you for another: then add quality_asked_for.",
        inputSchema: ["type": "object", "properties": [
            "supports": ["type": "string", "enum": .array(Supports.allCases.map { .string($0.rawValue) })],
            "quality": ["type": "string", "enum": .array(PrintQuality.allCases.map { .string($0.rawValue) })],
            "quality_asked_for": ["type": "boolean", "description": "The user asked for this quality in the conversation."],
        ]])

    public static let help = AgentTool(
        name: "build123d_help",
        description: "Python help() text for a build123d name, such as 'CounterSinkHole' or 'Box', or for one of "
            + "3-DPO's own modules that part.py imports, such as 'meshdoc.solid' or 'outlines'. "
            + "Use it instead of guessing an API or looking for source files.",
        inputSchema: ["type": "object", "properties": ["name": ["type": "string"]], "required": ["name"]])

    // An imported model is a mesh. These change it by adding a step to part.py, whose values become
    // parameters, and then build it. All sizes are in millimetres.

    public static let measure = AgentTool(
        name: "3dpo_measure",
        description: "Measure an imported mesh design: size, volume, separate bodies, the flat area it rests on, and its "
            + "circular openings, numbered from 0. Changes nothing. Only for a design made from a model file.",
        inputSchema: ["type": "object", "properties": [:]])

    public static let scale = AgentTool(
        name: "3dpo_scale",
        description: "Scale a finished design evenly, its holes, walls and clearances too, and build it. Give either factor "
            + "(1.5 is half as large again) or longest_mm, the length its longest side should have in mm. For an imported mesh, "
            + "or when the user wants the whole object larger or smaller; to change one dimension of a CAD design, edit its parameters.",
        inputSchema: ["type": "object", "properties": ["factor": ["type": "number"], "longest_mm": ["type": "number"]]])

    public static let addBase = AgentTool(
        name: "3dpo_add_base",
        description: "Join a flat slab under an imported mesh design and build it. thickness_mm is the slab's thickness; "
            + "margin_mm is how far it reaches beyond the part's footprint all round, 0 if left out.",
        inputSchema: ["type": "object", "properties": ["thickness_mm": ["type": "number"], "margin_mm": ["type": "number"]],
                      "required": ["thickness_mm"]])

    public static let fitTo = AgentTool(
        name: "3dpo_fit_to",
        description: "Replace an imported mesh design with a peg that fits one of its circular openings, and build it. "
            + "opening is the number 3dpo_measure gives it; clearance_mm is taken off the diameter, 0.3 if left out.",
        inputSchema: ["type": "object", "properties": ["opening": ["type": "integer"], "clearance_mm": ["type": "number"]],
                      "required": ["opening"]])

    public static let trace = AgentTool(
        name: "3dpo_trace",
        description: "Trace a picture the user attached, such as a logo or a drawing, into outlines with their holes, "
            + "width_mm or height_mm across (give one). Writes designs/<name>/<picture>.outline.json beside part.py, "
            + "which part.py reads with threedpo.outlines, and the app keeps it with the design. It traces what differs from "
            + "the picture's background, or what is opaque on a clear one; invert traces the other part, threshold (0 black "
            + "to 1 white) moves the line between dark and light, and transparency is auto, shape or ignore. "
            + "Give it the SVG where there is one: its own outlines are exact, and white on top of a darker shape cuts it.",
        inputSchema: [
            "type": "object",
            "properties": [
                "picture": ["type": "string", "description": "Its path in the working folder, such as ./attachments/logo.png"],
                "width_mm": ["type": "number"], "height_mm": ["type": "number"], "threshold": ["type": "number"],
                "invert": ["type": "boolean"],
                "transparency": ["type": "string", "enum": .array(TraceRequest.Transparency.allCases.map { .string($0.rawValue) })],
            ],
            "required": ["picture"],
        ])

    public static let fitTest = AgentTool(
        name: "3dpo_fit_test",
        description: "Make the fit test piece that designs/<name>/fit_test.py describes, check it, slice it, and show it to the "
            + "user under Print: a small print that tries one clearance of the design at five steps. Read FIT-GUIDE.md before "
            + "you write that file. Changes nothing in the design. Returns the clearance of each piece by its number of dots, "
            + "the print time and the preview path. around_mm is the clearance in the middle; leave it out for the design's own.",
        inputSchema: ["type": "object", "properties": ["around_mm": ["type": "number", "minimum": 0, "maximum": 10]]])

    public static let all = [build, slice, help, measure, scale, addBase, fitTo, trace, fitTest]

    /// A tool's name as an agent reports it in its events: `mcp__3dpo__3dpo_build`.
    public static func qualifiedName(_ tool: AgentTool) -> String { "mcp__\(serverName)__\(tool.name)" }
}

public struct ToolResult: Codable, Equatable, Sendable {
    public var isError: Bool
    /// What the agent reads back.
    public var text: String

    public init(isError: Bool = false, text: String) {
        self.isError = isError
        self.text = text
    }
}

/// Runs a tool call. A design's session implements it; the tool server calls it for a live agent
/// and the scripted agent calls it directly, so both go through the same code.
public protocol AgentToolHandler: Sendable {
    /// `tool` is the bare name, such as `3dpo_build`.
    func call(tool: String, arguments: JSONValue) async -> ToolResult
}

/// How an agent starts the helper that relays its tool calls to the app.
public struct ToolRelayCommand: Sendable, Equatable {
    /// The file name of the helper inside the app bundle, next to the app's own executable.
    public static let executableName = "3dpo-tool-relay"

    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]

    public init(executable: URL, arguments: [String] = [], environment: [String: String] = [:]) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}
