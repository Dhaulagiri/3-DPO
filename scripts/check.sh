#!/bin/sh
# The one command that says a commit is good. Run it from anywhere inside the repository.
#
#   scripts/check.sh
#
# It runs the toolkit's tests, the Swift package's tests, generates the Xcode project and builds
# the app with its tests. It does not run the UI tests, which need the owner to authenticate, and
# it starts no agent, no print and no slicer window.
set -eu
cd "$(dirname "$0")/.."

step() { printf '\n== %s\n' "$1"; }

step "toolkit tests (uv run pytest)"
uv run pytest -q

step "package tests (swift test)"
swift test --package-path app/Packages/ThreeDPOKit --quiet --skip AppUITests
# The window's tests each put a real window on the main thread and give it the keyboard. Run side
# by side they take it from one another, and one fails now and then, so they run one at a time.
swift test --package-path app/Packages/ThreeDPOKit --quiet --skip-build --filter AppUITests --no-parallel

step "Xcode project (xcodegen generate)"
(cd app && xcodegen generate --quiet)

step "app and UI tests build (xcodebuild build-for-testing)"
xcodebuild -project app/3-DPO.xcodeproj -scheme 3-DPO -derivedDataPath app/build \
    -destination 'platform=macOS' build-for-testing -quiet

# Xcode has put the app it built on this Mac's lists, beside the one the owner uses.
step "the built app is off this Mac's lists again"
scripts/unregister.sh

printf '\nAll checks passed.\n'
