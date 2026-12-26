#!/bin/sh
# Shows that the Finder can draw, preview and open a saved design, with the app as it is built.
#
#   scripts/quicklook.sh <report-folder>
#
# It builds the app and registers it and its two Quick Look extensions with this Mac, which is why
# it is not part of scripts/check.sh. Then it has a scripted launch save a design, asks Quick Look
# for its thumbnail and its preview, and opens it the way a double click in the Finder does. At the
# end, however it ends, everything it registered is unregistered again, and that is checked.
#
# No agent, engine, slicer or link is started. Two windows of the app and one of Quick Look are on
# screen for a few seconds each. The preview is read from the extension's own log and not from a
# picture of the screen, which would need permission; its looks are in the tests of `DesignPreview`.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd -P)
[ $# -eq 1 ] || { sed -n '2,/^$/s/^# \{0,1\}//p' "$0" >&2; exit 2; }
mkdir -p "$1"
folder=$(cd "$1" && pwd -P)
[ -z "$(ls -A "$folder")" ] || { echo "quicklook: the report folder is not empty." >&2; exit 2; }
app=$repo/app/build/Build/Products/Debug/3-DPO.app
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
python=$repo/.venv/bin/python
design=$folder/Block.3dpo

# Only what this script started is ever stopped, by its own number.
pids=
stop() { for pid in $pids; do kill "$pid" 2> /dev/null || true; done; pids=; }
clean() {
    status=$?
    trap - EXIT
    stop
    sleep 1
    if "$repo/scripts/unregister.sh" "$app"; then echo "ok    the app and both extensions are unregistered again"; else status=1; fi
    exit "$status"
}
trap clean EXIT
trap 'exit 130' INT TERM HUP
ok() { echo "ok    $1"; }
fail() { echo "FAILED: $1" >&2; exit 1; }
# wait_for <seconds> <command…>
wait_for() {
    left=$1; shift
    while ! "$@" > /dev/null 2>&1; do [ "$left" -gt 0 ] || return 1; left=$((left - 1)); sleep 1; done
}
# seen <report> <Python expression over `r`>
seen() { "$python" -I -c 'import json, sys; r = json.load(open(sys.argv[1])); sys.exit(not eval(sys.argv[2]))' "$1" "$2"; }

echo "Building the app…"
(cd "$repo/app" && xcodegen generate --quiet)
xcodebuild -project "$repo/app/3-DPO.xcodeproj" -scheme 3-DPO -derivedDataPath "$repo/app/build" \
    -destination 'platform=macOS' build -quiet > "$folder/build.log" 2>&1 || fail "the app did not build: see build.log"

env -i HOME="$HOME" USER="$(id -un)" TMPDIR="${TMPDIR:-/tmp}" PATH=/usr/bin:/bin THREEDPO_SCRIPTED=1 \
    THREEDPO_SCRIPTED_PROMPT="Make a block 40 x 20 x 10 mm with a 6 mm hole straight down through the middle." \
    THREEDPO_SCRIPTED_SAVE="$design" THREEDPO_SCRIPTED_REPORT="$folder/saved.json" \
    "$app/Contents/MacOS/3-DPO" -ApplePersistenceIgnoreState YES > "$folder/app.log" 2>&1 &
pids=$!
wait_for 90 test -s "$folder/saved.json" || fail "the app saved no design"
stop
[ -s "$design/QuickLook/Preview.png" ] || fail "the saved design has no picture in it"
ok "a design was made and saved, with its picture in it"
seen "$folder/saved.json" 'len(r["atLaunch"]["shareMenu"]) == 1 and len(r["atLaunch"]["shareMenu"][0]) == 5' \
    || fail "the File menu does not have the app’s own Share menu and no other"
ok "the File menu has one Share menu, the app’s own"

"$lsregister" -f "$app"
for extension in "$app"/Contents/PlugIns/*.appex; do pluginkit -a "$extension"; done
for name in thumbnail preview; do
    listed() { pluginkit -mAv -i "io.github.dhaulagiri.3dpo.$name" | grep -qF "$app"; }
    wait_for 10 listed || fail "the $name extension was not registered"
    # With another copy registered it would not be known whose picture this is.
    [ "$(pluginkit -mADv -i "io.github.dhaulagiri.3dpo.$name" | grep -c appex)" = 1 ] || fail "another copy of the $name extension is registered"
done
ok "both extensions are registered"
# The thumbnail service hears of it a moment later, and a request in that moment is lost.
sleep 3

# With -x the thumbnail is made by the system's thumbnail service, as the Finder's are. Without it
# qlmanage uses only its own old generators, and on macOS 27.4 waits forever for any folder that
# none of them knows, an ordinary one included.
mkdir "$folder/thumbnail"
qlmanage -t -x -s 512 -o "$folder/thumbnail" "$design" > "$folder/thumbnail.log" 2>&1 &
pids=$!
wait_for 30 test -s "$folder/thumbnail/Block.3dpo.png" || fail "qlmanage -t made no thumbnail: see thumbnail.log"
wait "$pids" || true
pids=
"$python" -I - "$design/QuickLook/Preview.png" "$folder/thumbnail/Block.3dpo.png" <<'PYTHON' || fail "the thumbnail is not the design’s picture"
import sys
from PIL import Image, ImageChops, ImageStat
kept, drawn = (Image.open(path).convert("RGB") for path in sys.argv[1:])
difference = ImageStat.Stat(ImageChops.difference(kept, drawn.resize(kept.size))).mean
spread = max(ImageStat.Stat(drawn).stddev)
print(f"      {drawn.size[0]} x {drawn.size[1]} pixels, mean difference from the design's picture {max(difference):.2f} of 255, spread {spread:.0f}")
sys.exit(max(difference) > 3 or spread < 5)
PYTHON
ok "qlmanage -t -x draws the design’s picture"

since=$(date '+%Y-%m-%d %H:%M:%S')
qlmanage -p "$design" > "$folder/preview.log" 2>&1 &
pids=$!
shown() {
    /usr/bin/log show --style compact --start "$since" --predicate 'subsystem == "io.github.dhaulagiri.3dpo.design"' > "$folder/preview-extension.log"
    grep -q 'shown: .*in a window true' "$folder/preview-extension.log"
}
wait_for 20 shown || fail "qlmanage -p did not show the preview: see preview.log and preview-extension.log"
grep -Eq 'prepared: picture [1-9][0-9]* bytes, iteration true' "$folder/preview-extension.log" || fail "the preview had no picture or no figures"
sed -nE 's/^.*preview\] (prepared|shown)/      \1/p' "$folder/preview-extension.log"
stop
ok "qlmanage -p shows the picture and the part’s figures"

open -n -a "$app" --env THREEDPO_SCRIPTED=1 --env THREEDPO_SCRIPTED_REPORT="$folder/opened.json" "$design" \
    --args -ApplePersistenceIgnoreState YES
opened() { test -s "$folder/opened.json"; }
wait_for 60 opened || { pids=$(pgrep -f "^$app/Contents/MacOS/3-DPO" || true); fail "the app did not open the design"; }
pids=$("$python" -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["processID"])' "$folder/opened.json")
seen "$folder/opened.json" 'r["atLaunch"]["documentName"].startswith("Block") and len(r["afterTheTurn"]["iterations"]) == 1 and r["afterTheTurn"]["hasPart"] and len(r["atLaunch"]["documents"]) == 1' \
    || fail "the app opened something else: see opened.json"
ok "opened as from the Finder: the design, its iteration and its part, and no empty window beside it"
