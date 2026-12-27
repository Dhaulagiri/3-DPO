#!/bin/sh
# Builds the app as it is released: in Release, with its own Python inside it, and signed.
#
#   scripts/release-build.sh [--python <folder>] [<signing identity>]
#
# The identity is the name of a "Developer ID Application" certificate in the keychain. Without one
# the app is signed ad hoc, which runs on this Mac and cannot be notarised. --python takes a folder
# scripts/bundle-python.sh has made, to save making it again.
#
# The app ends up in app/build/release/3-DPO.app. It is not notarised, not put in a disk image and
# not opened.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd -P)
fail() { echo "release-build: $1" >&2; exit 1; }
step() { printf '\n== %s\n' "$1"; }

python=
if [ "${1:-}" = --python ]; then
    [ $# -ge 2 ] || fail "--python needs a folder."
    python=$2
    shift 2
fi
case ${1:-} in --*) sed -n '2,/^set/s/^# \{0,1\}//p' "$0" >&2; exit 2 ;; esac
identity=${1:--}

# Gone first, so that a build that fails leaves none behind.
app=$repo/app/build/release/3-DPO.app
rm -rf "$app"

if [ -z "$python" ]; then
    step "Python for the app"
    python=$repo/app/build/python
    "$repo/scripts/bundle-python.sh" "$python"
fi
[ -x "$python/bin/python3" ] && [ -f "$python/ThirdPartyNotices.txt" ] || fail "$python is not a bundled Python."

step "the app in Release"
built=$repo/app/build/Build/Products/Release/3-DPO.app
# Xcode puts what it builds on this Mac's lists, beside the app the owner uses.
trap '"$repo/scripts/unregister.sh" "$built"; "$repo/scripts/unregister.sh" "$app"' EXIT
(cd "$repo/app" && xcodegen generate --quiet)
# Without the entitlement that lets a debugger attach, which Xcode adds and notarisation refuses.
xcodebuild -project "$repo/app/3-DPO.xcodeproj" -scheme 3-DPO -configuration Release -derivedDataPath "$repo/app/build" \
    -destination 'generic/platform=macOS' ARCHS=arm64 CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO build -quiet

mkdir -p "$(dirname "$app")"
ditto "$built" "$app"
contents=$app/Contents

step "Python and the notices into the app"
# Resources, because a folder of code and other files mixed is not a bundle macOS knows. Only signed
# code may be in Frameworks and Helpers; here, the app's signature covers every file.
ditto "$python" "$contents/Resources/python"
mv "$contents/Resources/python/ThirdPartyNotices.txt" "$contents/Resources/ThirdPartyNotices.txt"
# The standard About window shows a file of this name.
textutil -convert rtf -encoding UTF-8 -font Helvetica -fontsize 11 -output "$contents/Resources/Credits.rtf" "$contents/Resources/ThirdPartyNotices.txt"

plist=$contents/Info.plist

step "the commit it is built from"
# The About window shows it after the version. "-dirty" says that files were changed since.
commit=$(git -C "$repo" describe --always --dirty --abbrev=7 --exclude='*')
/usr/libexec/PlistBuddy -c "Add :ThreeDPOCommit string $commit" "$plist"

step "updates"
# Only a released app looks for updates: the list of releases is the newest GitHub release's, and
# each update must be signed with the key whose public half is in scripts/release. So must the list
# itself, which has to name this app: whoever can change what GitHub serves, without the key, can
# then neither offer an update nor hold one back by leaving it off the list unnoticed. An update
# is checked against the key before it is unpacked, which Sparkle asks for before it will check
# the list.
/usr/libexec/PlistBuddy -c "Add :SUFeedURL string https://github.com/Dhaulagiri/3-DPO/releases/latest/download/appcast.xml" "$plist"
/usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $(cat "$repo/scripts/release/sparkle-public-key")" "$plist"
/usr/libexec/PlistBuddy -c "Add :SUVerifyUpdateBeforeExtraction bool true" "$plist"
/usr/libexec/PlistBuddy -c "Add :SURequireSignedFeed bool true" "$plist"
/usr/libexec/PlistBuddy -c "Add :SURequireFeedBundleIdentifier bool true" "$plist"

step "signing"
# The compiler leaves a table for debuggers in each program, with the name of every source folder in
# it. The copy a crash report needs is beside the app Xcode built, in the .dSYM folders.
find "$contents/MacOS" "$contents"/PlugIns/*/Contents/MacOS -type f -exec strip -S -x {} + 2> /dev/null
timestamp=--timestamp
[ "$identity" != - ] || timestamp=--timestamp=none
sign() { codesign --force --options runtime "$timestamp" --sign "$identity" "$@"; }
# From the inside out: a signature covers the ones inside it.
find "$contents/Resources/python" -type f \( -name '*.so' -o -name '*.dylib' \) -print0 \
    | xargs -0 codesign --force --options runtime "$timestamp" --sign "$identity" 2> "$repo/app/build/signing.log" \
    || { cat "$repo/app/build/signing.log" >&2; fail "The libraries could not be signed."; }
if [ "$identity" = - ]; then
    sign --identifier io.github.dhaulagiri.3dpo.python --entitlements "$repo/scripts/release/python-adhoc.entitlements" "$contents/Resources/python/bin/python3"
else
    sign --identifier io.github.dhaulagiri.3dpo.python "$contents/Resources/python/bin/python3"
fi
sign --identifier io.github.dhaulagiri.3dpo.tool-relay "$contents/MacOS/3dpo-tool-relay"
# Sparkle's helpers, as its documentation signs them; the downloader keeps the entitlements it has.
sparkle=$contents/Frameworks/Sparkle.framework
sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
for name in Thumbnail Preview; do
    sign --entitlements "$repo/app/Extensions/$name/$name.entitlements" "$contents/PlugIns/$name.appex"
done
sign "$app"

step "checking"
codesign --verify --deep --strict "$app"
# --deep does not look for code in Resources. Notarisation does, and wants each signed and hardened.
find "$app" -type f \( -perm +111 -o -name '*.so' -o -name '*.dylib' \) | while IFS= read -r file; do
    case $(file -b "$file") in Mach-O*) ;; *) continue ;; esac
    codesign --verify --strict "$file" || fail "${file#"$app"/} is not signed."
    codesign --display --verbose=2 "$file" 2>&1 | grep -q 'flags=.*runtime' || fail "${file#"$app"/} is not hardened."
    ! codesign --display --entitlements - "$file" 2> /dev/null | grep -q get-task-allow || fail "${file#"$app"/} may be debugged."
done
for place in "$HOME" "$repo"; do
    found=$(grep -rlaF "$place" "$app" || true)
    [ -z "$found" ] || fail "These have the name of a folder on this Mac in them: $found"
done
echo "$app: $(du -sm "$app" | cut -f1) MB, of which Python is $(du -sm "$contents/Resources/python" | cut -f1) MB"
