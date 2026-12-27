#!/bin/sh
# The one command that says a commit is good. Run it from anywhere inside the repository.
#
#   scripts/check.sh
#
# It runs the toolkit's tests, the Swift package's tests, generates the Xcode project and builds
# the app with its tests. It does not run the UI tests, which need the owner to authenticate, and
# it starts no agent, no print and no slicer window.
#
# The steps run side by side, each writing to a file of its own. A step that fails has its output
# printed, and the others still finish, so one run shows everything that is wrong.
set -eu
cd "$(dirname "$0")/.."

package=app/Packages/ThreeDPOKit
# How many of the package's test processes run at once. With many more, the window's tests, which
# give a window a few seconds to be drawn as its picture shows it, start to miss on a busy Mac.
at_once=$(($(sysctl -n hw.ncpu) / 2 + 1))

# The package's suites of tests that measure how long something takes. They run last, by themselves.
timed='TimedTests/'

# run <name> <command...>: keeps what the command prints, how it ended and how long it took.
# A name is one word.
run() {
    name=$1
    shift
    from=$(date +%s)
    code=0
    "$@" > "$logs/$name.log" 2>&1 || code=$?
    echo "$code $(($(date +%s) - from))" > "$logs/$name.result"
}

if [ "${1:-}" = --package-tests ]; then
    # One of the processes started below: a test target, or one suite of the window's tests.
    logs=$2
    # The window's tests each lay out a real window on the main thread and give it the keyboard.
    # Side by side in one process they take it from one another, so they run one at a time.
    case $3 in AppUITests.*) one_at_a_time=--no-parallel ;; *) one_at_a_time= ;; esac
    # The tests are already built, so the processes can share the build folder, which each would
    # otherwise wait its turn for.
    run "$3" swift test --package-path "$package" --skip-build --ignore-lock --quiet $one_at_a_time \
        --filter "^$3[./]" --skip "$timed"
    exit 0
fi

logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
began=$(date +%s)

app_build() {
    # `run` reads how this ends, and inside a test like that the shell does not stop at a command
    # that fails, so each step's result is kept by hand. The last step's alone would say that a
    # build that failed had passed.
    built=0
    (cd app && xcodegen generate --quiet) &&
        xcodebuild -project app/3-DPO.xcodeproj -scheme 3-DPO -derivedDataPath app/build \
            -destination 'platform=macOS' build-for-testing -quiet || built=$?
    # Xcode has put the app it built on this Mac's lists, beside the one the owner uses. Also after
    # a build that failed, which may have got as far as that.
    scripts/unregister.sh || return
    return "$built"
}

# The toolkit's tests need nothing from the Swift build, so they run while it is made. A file's
# tests stay in one process, which starts the worker and the slicer they share once. One test
# measures how long a rebuild takes, which only means something on a quiet Mac; it runs near the end.
run toolkit-tests uv run pytest -q -n 4 --dist loadfile -m "not timed" &

printf '== building the package and its tests\n'
run package-build swift build --package-path "$package" --build-tests

if [ "$(cut -d' ' -f1 "$logs/package-build.result")" -eq 0 ]; then
    # Each test target has a process of its own, and so has each suite of the window's tests. What
    # to run is read from the list of what was built, so a new target or suite is never left out.
    tests=$(swift test list --package-path "$package" --skip-build --ignore-lock)
    targets=$(echo "$tests" | sed -n -E 's/^([A-Za-z0-9_]+)\..*/\1/p' | sort -u | grep -v '^AppUITests$')
    window_suites=$(echo "$tests" | grep -v "$timed" | sed -n -E 's/^(AppUITests\.[A-Za-z0-9_]+).*/\1/p' | sort -u)
    [ -n "$targets" ] && [ -n "$window_suites" ] || { echo "The list of tests is not as expected, so some would not have run." >&2; exit 1; }

    printf '== running the tests and building the app\n'
    run app-and-ui-tests-build app_build &
    # The suites of pictures take the longest and the targets that start the real worker come
    # next, so those start first and the short ones fit in beside them.
    # shellcheck disable=SC2086  # one name to a line
    printf '%s\n' $targets $window_suites |
        awk '/ReferenceImage/ { print; next } { rest = rest $0 "\n" } END { printf "%s", rest }' |
        xargs -P "$at_once" -n 1 "$0" --package-tests "$logs" &
fi
wait

run toolkit-timed-test uv run pytest -q -m timed
if [ "$(cut -d' ' -f1 "$logs/package-build.result")" -eq 0 ]; then
    run package-timed-tests swift test --package-path "$package" --skip-build --quiet --no-parallel --filter "$timed"
fi

failed=""
for result in "$logs"/*.result; do
    name=$(basename "$result" .result)
    read -r code seconds < "$result"
    if [ "$code" -eq 0 ]; then
        printf 'ok      %4ss  %s\n' "$seconds" "$name"
    else
        printf 'FAILED  %4ss  %s\n' "$seconds" "$name"
        failed="$failed $name"
    fi
done
for name in $failed; do
    printf '\n== %s\n' "$name"
    cat "$logs/$name.log"
done
[ -z "$failed" ] || { printf '\nSome checks failed, after %s seconds.\n' "$(($(date +%s) - began))"; exit 1; }
printf '\nAll checks passed, in %s seconds.\n' "$(($(date +%s) - began))"
