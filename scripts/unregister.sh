#!/bin/sh
# Takes a built copy of the app, and the Quick Look extensions in it, off this Mac's lists. Xcode
# puts every app it builds on them, and a copy left there may be the one that opens the owner's
# designs, or draws them in the Finder.
#
#   scripts/unregister.sh [<app>]      the app is app/build's unless named
#
# Fails if any of it is still listed afterwards.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd -P)
app=${1:-$repo/app/build/Build/Products/Debug/3-DPO.app}
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# It fails for an app that is not listed, which is what is wanted here.
# Apps inside it too, such as Sparkle's Updater.app.
find "$app/Contents/Frameworks" -name '*.app' -prune 2> /dev/null | while IFS= read -r inner; do
    "$lsregister" -u "$inner" > /dev/null 2>&1 || true
done
"$lsregister" -u "$app" > /dev/null 2>&1 || true
for extension in "$app"/Contents/PlugIns/*.appex; do
    [ ! -d "$extension" ] || pluginkit -r "$extension" 2> /dev/null || true
done
# Both lists are kept by other processes, which take a moment.
for _ in 1 2 3 4 5 6 7 8 9 10; do
    left=$({ "$lsregister" -dump; pluginkit -mADv; } 2> /dev/null | grep -F "$app" || true)
    [ -n "$left" ] || exit 0
    sleep 1
done
echo "Still registered:" >&2
echo "$left" >&2
exit 1
