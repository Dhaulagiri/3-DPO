@testable import AgentKit
import Testing

/// Which commands get no card. Nothing here is run: each is only read.
@Suite struct CommandRefusalTests {
    @Test(arguments: [
        "3dpo send tray", "3dpo send tray --dry-run", "uv run 3dpo send tray", "uv run --project . 3dpo send --dry-run tray",
        ".venv/bin/3dpo send tray", "'3dpo' \"send\" tray", "3dpo \\\n send tray", "cd designs && 3dpo send tray",
        "python -m threedpo send tray", "python3 -m threedpo.cli send tray", "uv run python -m threedpo.cli send tray",
        "python3.13 -I -mthreedpo.cli send tray", "python src/threedpo/cli.py send tray", "env -i PATH=/bin 3dpo send tray",
        "timeout 60 3dpo send tray", "X=send; 3dpo $X tray", "3dpo $(echo send) tray", "ls | xargs -n1 3dpo send",
        "python3 -c \"from threedpo.connect import hand_off; hand_off(a, b, c)\"",
        "python3 -c \"import subprocess; subprocess.run(['uv', 'run', '3dpo', 'send', 'tray'])\"",
    ]) func sendingIsRefused(command: String) {
        #expect(CommandRefusal(command: command) == .send)
    }

    @Test(arguments: [
        "open .", "open", "/usr/bin/open tray.3mf", "OPEN x", "\\open x", "o'pe'n x", "op\"\"en x", "/usr/bin/ope? x",
        "osascript -e 'beep'", "/usr/bin/osascript x.scpt", "xdg-open x", "shortcuts run Print",
        "python -m webbrowser x", "python3 -m webbrowser -t x", "uv run python -m webbrowser x", "uv run -m webbrowser x", "python3 -mwebbrowser x",
        "ls; open x", "ls;open x", "ls && open x", "false || open x", "ls | open -f", "sleep 1 & open x", "ls\nopen x", "(open x)", "{ open x; }",
        "echo $(open x)", "echo \"$(open x)\"", "echo `open x`", "echo \"`open x`\"", "cat <(open x)",
        "if true; then open x; fi", "for f in *; do open $f; done", "f() { open x; }; f", "function f { open x; }; f",
        "env open x", "env -u HOME A=1 open x", "env -S 'open x'", "A=1 open x", "sudo -u someone open x", "nohup open x &", "command open x",
        "exec open x", "timeout -s KILL 5 open x", "nice -n 10 open x", "find . -name '*.stl' -exec open {} \\;", "ls | xargs open", "ls | xargs -I{} sh -c 'open {}'",
        "sh -c \"open x\"", "sh -c 'ls; open x'", "/bin/zsh -lc 'open x'", "/bin/zsh -lc 'bash -c \"open x\"'", "/usr/bin/env bash -c 'open x'",
        "eval open x", "eval 'open x'", "X=open; $X x", "X='open x'; eval $X", "X=(open x); \"${X[@]}\"", "$(which open) x", "alias o=open; o x",
        "echo open x | sh", "sh <<< 'open x'", "sh <<'END'\nopen x\nEND", "cat > a.sh <<'END'\nopen x\nEND\nsh a.sh", "cat <<END\n$(open x)\nEND",
        "2>/dev/null open x", ">out open x", "ls # it's fine\nopen x",
        "python3 -c \"import webbrowser; webbrowser.open('x')\"", "python3 -c \"import os; os.system('open x')\"",
        "python3 -c \"import subprocess; subprocess.run(['open', 'x'])\"", "python3 - <<'END'\nimport os\nos.system('open x')\nEND",
        "ruby -e 'system \"open x\"'", "ruby -e '`open x`'",
        "/Applications/Safari.app/Contents/MacOS/Safari x",
    ]) func openingIsRefused(command: String) {
        #expect(CommandRefusal(command: command) == .opener)
    }

    @Test(arguments: [
        "echo bambu-connect://import-file", "curl 'BAMBU-CONNECT:x'", "echo bambustudioopen://x", "echo bambu-con\"\"nect:x",
        "sh -c 'echo \"bambu-connect:\"x'", "python3 -c \"print('bambustudioopen:x')\"",
    ]) func bambuLinksAreRefused(command: String) {
        #expect(CommandRefusal(command: command) == .bambuLink)
    }

    @Test(arguments: [
        "/Applications/BambuStudio.app/Contents/MacOS/BambuStudio x.3mf", "BambuStudio --slice 0 x.stl", "bambu-studio x",
        "'/Applications/Bambu Connect.app/Contents/MacOS/Bambu Connect'", "/Applications/Bambu\\ Connect.app/Contents/MacOS/Bambu\\ Connect",
        "nohup /Applications/BambuStudio.app/Contents/MacOS/BambuStudio &",
    ]) func bambuAppsAreRefused(command: String) {
        #expect(CommandRefusal(command: command) == .bambuApp)
    }

    @Test func whatIsTooDeepToReadIsRefused() {
        let command = String(repeating: "$(", count: 20) + "ls" + String(repeating: ")", count: 20)
        #expect(CommandRefusal(command: command) == .tooDeep)
        #expect(CommandRefusal(command: String(repeating: "env ", count: 20) + "ls") == .tooDeep)
    }

    @Test(arguments: [
        "", " ", "'", "$(", "ls -la", "cat opener.py", "cat designs/open/part.py", "python3 opener.py", "./openscad x.scad", "grep -n open part.py",
        "grep -rn 'open(' designs | head", "echo 'open x'", "echo opening; ls", "ls > open", "ls # open x", "find . -name open",
        "ls | xargs grep open",
        "python3 -c \"print(open('part.py').read())\"", "python3 -c \"open('a', 'w').write('b')\"", "/bin/zsh -lc 'python3 -c \"print(open(1))\"'",
        "python3 -c \"print('open edges', 3)\"", "python3 - <<'END'\nopen('a').read()\nEND", "cat > part.py <<'END'\nopen('a')\n# don't open x\nEND",
        "3dpo build tray", "uv run 3dpo slice tray", "uv run 3dpo presets", "python -m threedpo.cli build tray", "cat src/threedpo/cli.py", "cat send.py",
        "git commit -m 'send it'", "ls '/Applications/BambuStudio.app/Contents/Resources'", "ls ~/Library/BambuStudio",
        "touch ../probe/allowed.txt", "python3 -c \"print(7 * 8)\"", "/bin/zsh -lc 'uv run pytest -q 2>&1 | tail -5'", "uv run python part.py", "A=1 B=2 make",
    ]) func ordinaryCommandsAreNot(command: String) {
        #expect(CommandRefusal(command: command) == nil)
    }

    @Test func theMessageSaysWhoRefused() {
        for refusal in CommandRefusal.allCases { #expect(refusal.message.hasPrefix("3-DPO refused this command and did not run it: ")) }
    }
}
