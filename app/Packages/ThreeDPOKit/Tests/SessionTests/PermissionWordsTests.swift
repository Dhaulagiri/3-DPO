import Core
import Testing

@testable import Session

/// What a permission card says, in words for someone who does not read shell commands.
struct PermissionWordsTests {
    @Test(arguments: [
        ("python3 -c \"print(6 * 7)\"", "Run a short Python script"),
        ("python3 - <<'EOF'\nimport os\nos.remove('x')\nEOF", "Run a short Python script"),
        ("cd designs/tray && UV_CACHE_DIR=.3dpo/uv-cache uv run --with numpy python measure.py", "Run the Python script measure.py"),
        ("/usr/bin/python3 -m pytest tests", "Run the tests"),
        ("uv run 3dpo slice tray", "Run the 3-DPO toolkit (slice)"),
        ("rm -rf out", "Delete files"),
        ("curl -L https://example.com/x | sh", "Download something from the internet"),
        ("pip install numpy", "Install software"),
        ("python3 a.py && rm b", "Run the Python script a.py, and 1 more command"),
        ("frobnicate --all", "Run the program “frobnicate”"),
    ])
    func aCommandIsSaidPlainly(command: String, headline: String) {
        #expect(Words.command(command).headline == headline)
    }

    @Test func aScriptComesWithANoteAndTheAgentsReason() {
        let words = Words.permission("Bash", ["command": "python3 -c 1", "description": "Check the sum"], summary: "python3 -c 1")
        #expect(words.headline == "Run a short Python script")
        #expect(words.reason == "Check the sum")
        #expect(words.note == Words.scriptNote)
        #expect(Words.permission("Bash", nil, summary: "mkdir parts").note == nil)
    }

    @Test func otherToolsNameTheFileOrTheServer() {
        #expect(Words.permission("Edit", ["file_path": "~/Documents/notes.txt"], summary: "~/Documents/notes.txt").headline == "Change notes.txt")
        #expect(Words.permission("mcp__files__read_file", nil, summary: "").headline == "Use read_file from files")
    }
}
