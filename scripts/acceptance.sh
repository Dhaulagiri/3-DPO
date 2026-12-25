#!/bin/sh
# The milestone run (docs/architecture.md), from inside the app.
#
#   scripts/acceptance.sh claude|codex <report-folder>
#   scripts/acceptance.sh --rehearse [--trouble] claude|codex <report-folder>
#   scripts/acceptance.sh [--rehearse] --example <name> claude|codex <report-folder>
#
# WITHOUT --rehearse THIS STARTS A LIVE AGENT, which costs the owner's subscription. It is run once per agent
# at a milestone. With it a stand-in plays the agent's part and no agent is started. Building
# and slicing are real in both, unless THREEDPO_BAMBU_STUDIO names a stand-in for a rehearsal.
# --trouble has the stand-in misbehave, to rehearse a run that fails.
#
# --example does one short run in place of the nine steps: a new design, one of the starter
# examples (tray, hook, knob, dinosaur, bee), its print file, and a report of its colours and cost.
#
# No link is opened and nothing is printed. The report folder is made here, has to be new or empty,
# and has to be outside the repository. It ends up with report.md, report.json, the pictures, the
# designs and what each step saw. The exit status is 0 only if every step passed.
#
# The app is started three times, so that the design is really closed and opened again. What it
# does in each is in app/App/Acceptance/AcceptanceRun.swift.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd -P)
usage() { sed -n '2,/every step passed/s/^# \{0,1\}//p' "$0" >&2; exit 2; }
fail() { echo "acceptance: $1 Nothing was started." >&2; exit 2; }

rehearse= trouble= example= limit=600
while [ $# -gt 0 ]; do
    case $1 in
        --rehearse) rehearse=yes ;;
        --trouble) trouble=yes limit=20 ;;
        --example) [ $# -gt 1 ] || usage; example=$2 limit=1200; shift ;;
        -*) usage ;;
        *) break ;;
    esac
    shift
done
[ $# -eq 2 ] || usage
agent=$1
case $agent in claude|codex) ;; *) usage ;; esac
[ -z "$trouble" ] || [ -n "$rehearse" ] || usage
[ -z "$trouble" ] || [ -z "$example" ] || usage
case $example in ''|tray|hook|knob|dinosaur|bee) ;; *) fail "There is no example called $example." ;; esac

mkdir -p "$2"
folder=$(cd "$2" && pwd -P)
if git -C "$folder" rev-parse --git-dir > /dev/null 2>&1; then
    rmdir "$folder" 2>/dev/null || true
    fail "The report folder has to be outside the repository."
fi
[ -z "$(ls -A "$folder")" ] || fail "The report folder is not empty."

# Everything a live turn would stumble over is looked for before one is spent.
python=$repo/.venv/bin/python
[ -x "$python" ] || fail "The Python environment is missing: run uv sync."
[ -d "${THREEDPO_BAMBU_STUDIO:-/Applications/BambuStudio.app}" ] || fail "Bambu Studio was not found."
if [ -z "$rehearse" ]; then
    [ -z "${THREEDPO_BAMBU_STUDIO:-}" ] || fail "THREEDPO_BAMBU_STUDIO is set, and a live run uses the real Bambu Studio."
    program=
    for place in "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin; do
        [ -n "$program" ] || [ ! -x "$place/$agent" ] || program=$place/$agent
    done
    [ -n "$program" ] || fail "$agent was not found where the app looks for it."
    [ "$agent" = claude ] || [ -e "$HOME/.codex/auth.json" ] || fail "Codex is not signed in."
fi

echo "Building the app…"
(cd "$repo/app" && xcodegen generate --quiet)
xcodebuild -project "$repo/app/3-DPO.xcodeproj" -scheme 3-DPO -derivedDataPath "$repo/app/build" \
    -destination 'platform=macOS' build -quiet > "$folder/build.log" 2>&1 || fail "The app did not build: see build.log."
app=$repo/app/build/Build/Products/Debug/3-DPO.app/Contents/MacOS/3-DPO

report() { "$python" -I "$repo/scripts/acceptance/report.py" "$@"; }
report model "$folder" || fail "The model files could not be made."

work= pid=
# Only what this script started is ever stopped, by its own number.
stop() {
    [ -n "$pid" ] || return 0
    kill "$pid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    kill -KILL "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    pid=
}
clean() {
    stop
    [ -z "$work" ] || rm -rf "$work"
    # Xcode put the app it built on this Mac's lists, beside the one the owner uses.
    "$repo/scripts/unregister.sh" || true
}
trap clean EXIT
trap 'exit 130' INT TERM HUP
if [ -n "$rehearse" ]; then
    work=$(temp=${TMPDIR:-/tmp}; mktemp -d "${temp%/}/3dpo-rehearsal.XXXXXX")
    cp "$repo/scripts/acceptance/tray.py" "$repo/scripts/acceptance/bee.py" "$work/"
fi

# phase <name> <seconds>: one launch, from the environment a Mac gives an app opened in the Finder,
# so that neither a key nor a setting in this shell reaches the agent.
phase() {
    echo "Phase: $1 (up to $(($2 / 60)) minutes)"
    set -- "$1" "$2" HOME="$HOME" USER="${USER:-$(id -un)}" LOGNAME="${LOGNAME:-$(id -un)}" SHELL="${SHELL:-/bin/zsh}" \
        TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
        THREEDPO_ACCEPTANCE="$folder" THREEDPO_ACCEPTANCE_AGENT="$agent" THREEDPO_ACCEPTANCE_PHASE="$1" \
        THREEDPO_ACCEPTANCE_TURN_LIMIT="$limit" THREEDPO_FAKE_LINKS_FILE="$folder/links.txt"
    [ -z "$example" ] || set -- "$@" THREEDPO_ACCEPTANCE_EXAMPLE="$example"
    [ -z "$rehearse" ] || set -- "$@" THREEDPO_REHEARSAL="$work"
    [ -z "$trouble" ] || set -- "$@" THREEDPO_REHEARSAL_TROUBLE=1
    [ -z "${THREEDPO_BAMBU_STUDIO:-}" ] || set -- "$@" THREEDPO_BAMBU_STUDIO="$THREEDPO_BAMBU_STUDIO"
    name=$1 seconds=$2
    shift 2
    env -i "$@" "$app" -ApplePersistenceIgnoreState YES > "$folder/app-$name.log" 2>&1 &
    pid=$!
    waited=0
    while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt "$seconds" ]; do sleep 1; waited=$((waited + 1)); done
    if kill -0 "$pid" 2>/dev/null; then
        echo "The app was still running after $seconds seconds and was stopped." | tee -a "$folder/app-$name.log"
        stop
    else
        wait "$pid" 2>/dev/null || true
        pid=
    fi
}
# Each agent turn's limit, and time for the building, slicing and drawing around it.
if [ -n "$example" ]; then
    phase example $((limit + 900))
else
    phase new $((2 * limit + 900))
    phase reopened $((limit + 600))
    phase model $((limit + 900))
fi

status=0
report write "$folder" "$agent" ${example:+--example} ${rehearse:+--rehearsal} ${THREEDPO_BAMBU_STUDIO:+--stand-in-slicer} || status=$?
echo "Report: $folder/report.md"
exit "$status"
