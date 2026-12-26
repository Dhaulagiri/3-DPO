#!/bin/sh
# Puts together the Python a released app carries: an interpreter, the toolkit in src/threedpo and
# the packages uv.lock names, in one folder that works wherever it is moved to.
#
#   scripts/bundle-python.sh <folder>      the folder is made, or made again if this script made it
#
# scripts/release-build.sh runs this and puts the folder in the app. The check never does. It needs
# uv, zstd (`brew install zstd`) and, the first time, the network.
#
# What is in the folder:
#   bin/python3               the interpreter
#   lib/python3.12/           its library, with the toolkit and the packages in site-packages
#   python-version.txt        the interpreter's version, for the app's Settings
#   ThirdPartyNotices.txt     the licences of all of it (scripts/release/notices.py)
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd -P)

# From the makers of the Python that uv installs. The full build, because only that one has the
# licences of the libraries inside the interpreter. To move to another version, take the new sum
# from SHA256SUMS in the same release.
version=3.12.16
release=20261215
sum=048c169011966390a1532ff083434b22a8e2fbbf8d70d8a315f4ed1b65152ba2
name=cpython-$version+$release-aarch64-apple-darwin-pgo+lto-full.tar.zst
address=https://github.com/astral-sh/python-build-standalone/releases/download/$release/$(echo "$name" | sed 's/+/%2B/g')
minor=${version%.*}

fail() { echo "bundle-python: $1" >&2; exit 1; }
step() { echo "Python: $1"; }
[ $# -eq 1 ] || { sed -n '2,/^set/s/^# \{0,1\}//p' "$0" >&2; exit 2; }
command -v uv > /dev/null || fail "uv was not found."
command -v zstd > /dev/null || fail "zstd was not found: brew install zstd."
[ "$(uname -m)" = arm64 ] || fail "The app is for Apple silicon, and so is the Mac that builds it."
mkdir -p "$(dirname "$1")"
target=$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")
[ ! -e "$target" ] || [ -f "$target/python-version.txt" ] || fail "$target is there already and is not a bundled Python."

work=$(temp=${TMPDIR:-/tmp}; mktemp -d "${temp%/}/3dpo-python.XXXXXX")
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT TERM HUP

downloads=$repo/app/build/downloads
if [ ! -f "$downloads/$name" ]; then
    step "downloading $version"
    mkdir -p "$downloads"
    curl --fail --location --silent --show-error --proto '=https' --proto-redir '=https' -o "$work/download" "$address"
    mv "$work/download" "$downloads/$name"
fi
echo "$sum  $downloads/$name" | shasum -a 256 --check --status \
    || fail "$downloads/$name does not have the expected checksum. Remove it and look into why before trying again."
mkdir "$work/runtime"
zstd -dc "$downloads/$name" | tar -x -C "$work/runtime"
runtime=$work/runtime/python/install
library=$runtime/lib/python$minor
packages=$library/site-packages

step "installing the packages in uv.lock"
rm -rf "$packages"
mkdir "$packages"
# Without the tools for development. Only ready-made packages, each checked against the lock file's sum.
uv export --project "$repo" --frozen --no-dev --no-emit-project --quiet --output-file "$work/packages.txt" > /dev/null
uv pip install --quiet --python "$runtime/bin/python$minor" --break-system-packages --no-config --link-mode copy \
    --no-deps --require-hashes --only-binary :all: --requirements "$work/packages.txt"
(cd "$repo/src" && find threedpo -name __pycache__ -prune -o -type f -print0 | xargs -0 tar -cf -) | tar -xf - -C "$packages"

step "leaving out what the app does not use"
mv "$runtime/bin/python$minor" "$work/python3"
rm -rf "$runtime/bin" "$runtime/include" "$runtime/share"
mkdir "$runtime/bin"
mv "$work/python3" "$runtime/bin/python3"
# The interpreter holds all of libpython itself. The rest of lib is Tcl/Tk, for windows.
find "$runtime/lib" -mindepth 1 -maxdepth 1 ! -name "python$minor" -exec rm -rf {} +
(cd "$library" && rm -rf test idlelib tkinter turtledemo turtle.py ensurepip lib2to3 config-* EXTERNALLY-MANAGED \
    lib-dynload/_tkinter.* lib-dynload/_test* lib-dynload/_ctypes_test.* lib-dynload/_xxtestfuzz.* lib-dynload/xxsubtype.*)
# The packages' tests, one of which calls itself just "test"; hints for editors; the notes of where
# each was installed from; and pictures of wood and metal for drawing parts, which the app does not do.
rm -rf "$packages/test" "$packages/bin" "$packages/threejs_materials/pbr_properties/_assets" "$packages/jedi/third_party"
find "$packages" -type d -name tests -prune -exec rm -rf {} +
find "$packages" -type f \( -name '*.pyi' -o -name direct_url.json -o -name uv_cache.json -o -name INSTALLER -o -name REQUESTED \) -delete
find "$runtime" -type d -name __pycache__ -prune -exec rm -rf {} +

step "native code"
find "$runtime" -type f \( -name '*.so' -o -name '*.dylib' -o -path '*/bin/python3' \) > "$work/native"
while IFS= read -r file; do
    [ "$(lipo -archs "$file")" = arm64 ] || lipo -thin arm64 "$file" -output "$file"
    chmod u+w "$file"
    # Where the makers' own Macs had their libraries. Nothing may be loaded from there on another.
    otool -l "$file" | awk '/LC_RPATH/ { found = 1 } found && $1 == "path" { print $2; found = 0 }' | sort -u | while IFS= read -r path; do
        case $path in @*) ;; *) install_name_tool -delete_rpath "$path" "$file" 2> /dev/null ;; esac
    done
    own=$(otool -D "$file" | sed 1d)
    case $own in ''|@*) ;; *) install_name_tool -id "@rpath/$(basename "$file")" "$file" 2> /dev/null ;; esac
    strip -S -x "$file" 2> /dev/null
    # Changing a file spoils its signature. The app's build signs all of these again.
    codesign --force --sign - --timestamp=none "$file" 2> /dev/null
    outside=$(otool -L "$file" | sed 1d | awk '{ print $1 }' | grep -v -e '^@' -e '^/usr/lib/' -e '^/System/Library/' || true)
    [ -z "$outside" ] || fail "${file#"$runtime"/} would load a library that another Mac does not have: $outside"
done < "$work/native"

step "notices"
python=$runtime/bin/python3
"$python" -I -B "$repo/scripts/release/notices.py" "$work/runtime/python" "$repo/LICENSE" "$runtime/ThirdPartyNotices.txt"

step "compiling"
# The app is signed as a whole, so nothing may be added to it when it runs, and without these every
# start would compile every module again. They are never checked against the source's date, which
# copying the app may change. The names inside are cut off at the folder, which is a temporary one.
"$python" -I -B -m compileall -q -j 0 --invalidation-mode unchecked-hash -s "$runtime" "$library" > "$work/compile.log" \
    || { cat "$work/compile.log" >&2; fail "Something does not compile."; }
echo "version_info = $version" > "$runtime/python-version.txt"

step "checking"
rm -rf "$target"
mv "$runtime" "$target"
for place in "$HOME" "$repo" "$work"; do
    found=$(grep -rlaF "$place" "$target" || true)
    [ -z "$found" ] || fail "These have the name of a folder on this Mac in them: $found"
done
# Every module of the worker, from where the folder is now and from nowhere else.
(cd / && env -i "$target/bin/python3" -I -B -c '
import os, sys
import threedpo.lettering, threedpo.mesh_worker, threedpo.template, threedpo.worker
inside = os.path.realpath(sys.argv[1]) + os.sep
strays = [m.__file__ for m in list(sys.modules.values()) if getattr(m, "__file__", None) and not os.path.realpath(m.__file__).startswith(inside)]
# The designs a new window offers, with their pictures, and the font that the name tag is written in.
assert all(starter["picture"] for starter in threedpo.template.app_templates("part")["starters"])
assert threedpo.lettering.line("Zo\u00eb", 10).area > 0
sys.exit(f"Loaded from elsewhere: {strays}" if strays or not os.path.realpath(sys.prefix) + os.sep == inside else 0)
' "$target") || fail "The toolkit does not start from $target."
step "done, $(du -sm "$target" | cut -f1) MB in $target"
