#!/bin/sh
# Makes a release of the app, in two steps, so that a person sees it before anyone else can.
#
#   scripts/release.sh [<version>]    gets a release ready, as a draft on GitHub
#   scripts/release.sh --publish      publishes the draft
#
# The first step runs on main, up to date with GitHub and with nothing changed. It takes the notes
# in changes/ (changes/README.md), suggests the version from them unless one is given, and commits
# the new version and CHANGELOG.md. It builds, signs and notarizes the app (release-build.sh and
# release-notarize.sh), writes the list of releases the installed apps read, with updates from the
# last release that carry only what changed, and makes a draft GitHub release with the disk image,
# those files and the source of the LGPL libraries. Nobody sees a draft but the repository's owner.
#
# The second pushes the release commit to main, tags it and publishes the draft. From then on every
# installed copy is offered the update.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd -P)
fail() { echo "release: $1" >&2; exit 1; }
step() { printf '\n== %s\n' "$1"; }
cd "$repo"

github=Dhaulagiri/3-DPO
profile="3-DPO notary"
release=$repo/app/build/release
sparkle_bin=$repo/app/build/SourcePackages/artifacts/sparkle/Sparkle/bin
project=app/project.yml

setting() { sed -n "s/^    $1: \"\(.*\)\"$/\1/p" "$project"; }

case ${1:-} in
    --publish)
        version=$(setting MARKETING_VERSION)
        tag=v$version
        gh release view "$tag" --repo "$github" --json isDraft --jq .isDraft | grep -qx true || fail "There is no draft release $tag."
        # The release commit is the newest one called "3-DPO <version>". Other work may have been
        # put on top of it and pushed since; the draft was built from the release commit itself.
        commit=$(git log --format='%H %s' HEAD | awk -v subject="3-DPO $version" 'substr($0, 42) == subject { print $1; exit }')
        [ -n "$commit" ] || fail "There is no release commit of $version."
        git fetch -q origin main
        step "publishing $version"
        if git merge-base --is-ancestor "$commit" origin/main; then
            echo "main on GitHub has the release commit already."
        elif [ "$(git rev-parse HEAD)" = "$commit" ] && [ "$(git rev-parse HEAD~1)" = "$(git rev-parse origin/main)" ]; then
            git push origin HEAD:main || fail "GitHub refused the push to main. Nothing is published."
        else
            fail "main on GitHub has moved since the release was made ready, without the release commit. Make it ready again."
        fi
        # A run that stopped after this left the tag behind. It is the same tag, so it is kept.
        if git rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
            [ "$(git rev-parse "$tag^{commit}")" = "$commit" ] || fail "There is a tag $tag already, and it is not on the release commit."
        else
            git tag -a "$tag" -m "3-DPO $version" "$commit"
        fi
        git push origin "$tag" || fail "GitHub refused the tag. The draft is not published; run this again."
        gh release edit "$tag" --repo "$github" --target "$commit" --draft=false --latest
        echo "Published: https://github.com/$github/releases/tag/$tag"
        exit 0
        ;;
    -*) sed -n '2,/^set/s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac

step "before starting"
[ "$(git branch --show-current)" = main ] || fail "A release is made from main."
git diff --quiet HEAD && [ -z "$(git ls-files --others --exclude-standard)" ] || fail "Something is changed or new in the repository. Commit it or put it away first."
git fetch -q origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "main is not the same as on GitHub. Pull or push first."
gh auth status > /dev/null 2>&1 || fail "gh is not signed in to GitHub."
security find-identity -v -p codesigning | grep -q '"Developer ID Application: ' || fail "There is no Developer ID Application certificate in the keychain."
xcrun notarytool history --keychain-profile "$profile" > /dev/null 2>&1 || fail "notarytool has no profile \"$profile\". See docs/release.md."

previous=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2> /dev/null || true)
current=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
if [ -z "$previous" ]; then
    # The first release keeps the version and build the project has.
    version=${1:-$current}
else
    version=${1:-$(python3 scripts/release/changes.py next "${previous#v}")}
    build=$((build + 1))
fi
echo "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || fail "$version is not a version like 1.2.3."
tag=v$version
! git rev-parse -q --verify "refs/tags/$tag" > /dev/null || fail "$tag is already released."
echo "Last release: ${previous:-none}. This one: $version, build $build."

step "the version and the changelog"
notes=$repo/app/build/release-notes
mkdir -p "$notes"
python3 scripts/release/changes.py write "$version" "$notes/notes.md" "$notes/notes.html"
sed -i '' -e "s/^    MARKETING_VERSION: \".*\"$/    MARKETING_VERSION: \"$version\"/" \
    -e "s/^    CURRENT_PROJECT_VERSION: \".*\"$/    CURRENT_PROJECT_VERSION: \"$build\"/" "$project"
[ "$(setting MARKETING_VERSION) $(setting CURRENT_PROJECT_VERSION)" = "$version $build" ] || fail "The version could not be written into $project."
git add -A changes CHANGELOG.md "$project"
git commit -q -m "3-DPO $version"
# From here, a failure leaves the release commit, which only this Mac has.
undo="git reset --hard origin/main"
trap 'echo "release: stopped. The release commit is only on this Mac; \"$undo\" takes it away." >&2' EXIT

step "building"
scripts/release-build.sh "Developer ID Application"
scripts/release-notarize.sh "$profile"
dmg=$release/3-DPO-$version.dmg

step "the list of releases"
# generate_appcast reads every disk image in the folder. The last release's is there so that it
# can work out an update that carries only what changed since then.
updates=$release/updates
rm -rf "$updates"
mkdir -p "$updates"
cp "$dmg" "$updates/"
cp "$notes/notes.html" "$updates/3-DPO-$version.html"
[ -z "$previous" ] || gh release download "$previous" --repo "$github" --pattern '*.dmg' --dir "$updates"
"$sparkle_bin/generate_appcast" --account 3-DPO --download-url-prefix "https://github.com/$github/releases/download/$tag/" \
    --embed-release-notes --maximum-versions 1 --maximum-deltas 1 -o "$updates/appcast.xml" "$updates"
grep -q "sparkle:version=\"$build\"\|<sparkle:version>$build<" "$updates/appcast.xml" || fail "The list of releases does not have build $build."
# The app takes no list that is not signed (release-build.sh), and generate_appcast signs one only
# because the app says so. A list that went out unsigned would stop every installed copy updating.
"$sparkle_bin/sign_update" --verify --account 3-DPO "$updates/appcast.xml" > /dev/null || fail "The list of releases is not signed with the key the app has."
grep -q "<sparkle:bundleIdentifier>" "$updates/appcast.xml" || fail "The list of releases does not name the app."

step "the source of the LGPL libraries"
sources=$repo/app/build/release-sources
mkdir -p "$sources"
grep -v '^#' scripts/release/sources.txt | while read -r name sum address; do
    [ -f "$sources/$name" ] || curl -fsSL -o "$sources/$name" "$address" || fail "$name could not be downloaded."
    echo "$sum  $sources/$name" | shasum -a 256 -c --status || { rm -f "$sources/$name"; fail "$name is not the file whose sum is in sources.txt."; }
done

step "the draft on GitHub"
assets="$dmg $updates/appcast.xml"
for delta in "$updates"/*.delta; do [ -e "$delta" ] && assets="$assets $delta"; done
for name in $(grep -v '^#' scripts/release/sources.txt | cut -d' ' -f1); do assets="$assets $sources/$name"; done
# shellcheck disable=SC2086  # one file to a word
gh release create "$tag" --repo "$github" --draft --title "3-DPO $version" --notes-file "$notes/notes.md" $assets
trap - EXIT
echo
echo "Ready: $(gh release view "$tag" --repo "$github" --json url --jq .url)"
echo "Look it over, try the disk image, then run scripts/release.sh --publish."
echo "To give it up instead: gh release delete $tag --repo $github --yes && $undo"
