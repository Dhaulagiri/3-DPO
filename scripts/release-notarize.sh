#!/bin/sh
# Has Apple notarise the app scripts/release-build.sh made, and puts it in a disk image.
#
#   scripts/release-notarize.sh [<keychain profile>]
#
# The profile holds the Apple account notarytool signs in with, saved once with
# `xcrun notarytool store-credentials`; see docs/release.md. It is "3-DPO notary" unless named.
#
# The app is sent first and its ticket stapled to it, so that a copy taken out of the image opens
# without asking Apple. Then the image is signed, sent and stapled too. It ends up in
# app/build/release/3-DPO-<version>.dmg. Nothing is uploaded anywhere else.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd -P)
fail() { echo "release-notarize: $1" >&2; exit 1; }
step() { printf '\n== %s\n' "$1"; }
case ${1:-} in --*) sed -n '2,/^set/s/^# \{0,1\}//p' "$0" >&2; exit 2 ;; esac
profile=${1:-3-DPO notary}

release=$repo/app/build/release
app=$release/3-DPO.app
[ -d "$app" ] || fail "There is no $app. Run scripts/release-build.sh with a Developer ID identity first."
authority=$(codesign --display --verbose=2 "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)
case $authority in
    "Developer ID Application: "*) ;;
    *) fail "The app is signed by \"${authority:-nobody (ad hoc)}\". Apple notarises only an app signed with a Developer ID Application certificate." ;;
esac
identity=$authority
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
dmg=$release/3-DPO-$version.dmg

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# notarize <file>: sends it, waits for Apple's answer, and prints Apple's log if it was refused.
notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --output-format plist > "$work/answer.plist" \
        || fail "notarytool could not send $(basename "$1"). Is the profile \"$profile\" saved? See docs/release.md."
    status=$(/usr/libexec/PlistBuddy -c 'Print :status' "$work/answer.plist")
    if [ "$status" != Accepted ]; then
        id=$(/usr/libexec/PlistBuddy -c 'Print :id' "$work/answer.plist")
        xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true
        fail "Apple answered \"$status\" for $(basename "$1")."
    fi
}

step "the app to Apple"
ditto -c -k --keepParent "$app" "$work/3-DPO.zip"
notarize "$work/3-DPO.zip"
xcrun stapler staple -q "$app"

step "the disk image"
rm -f "$dmg"
mkdir "$work/image"
ditto "$app" "$work/image/3-DPO.app"
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -volname "3-DPO $version" -srcfolder "$work/image" -fs APFS -format ULFO "$dmg"
codesign --force --timestamp --sign "$identity" "$dmg"

step "the disk image to Apple"
notarize "$dmg"
xcrun stapler staple -q "$dmg"

step "checking"
spctl --assess --type execute "$app" || fail "Gatekeeper refuses the app."
spctl --assess --type open --context context:primary-signature "$dmg" || fail "Gatekeeper refuses the disk image."
xcrun stapler validate -q "$app"
xcrun stapler validate -q "$dmg"
echo "$dmg: $(du -sm "$dmg" | cut -f1) MB, notarised and stapled"
