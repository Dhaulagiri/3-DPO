#!/bin/sh
# Draws the site's social card again, after its heading, introduction or demo has changed.
#
#   scripts/social-card.sh
#
# It builds the site, serves it on this Mac only with scripts/social-card/card.html beside it, and
# has Google Chrome, without a window, take a 1200 x 630 picture of that page into
# site/public/social-card.png. Look at the picture before committing it.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd -P)
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
[ -x "$chrome" ] || { echo "Google Chrome is needed to draw the card." >&2; exit 1; }

(cd "$repo/site" && pnpm install --frozen-lockfile --silent && pnpm build --silent >/dev/null)

root=$(mktemp -d)
profile=$(mktemp -d)
server=
trap '[ -n "$server" ] && { kill "$server"; wait "$server" || :; } 2>/dev/null; rm -rf "$root" "$profile"' EXIT
cp -R "$repo/site/dist/." "$root/"
cp "$repo/scripts/social-card/card.html" "$root/social-card.html"

port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$root" >/dev/null 2>&1 &
server=$!
sleep 1

"$chrome" --headless=new --user-data-dir="$profile" --hide-scrollbars --force-device-scale-factor=1 \
    --window-size=1200,630 --virtual-time-budget=5000 \
    --screenshot="$repo/site/public/social-card.png" "http://127.0.0.1:$port/social-card.html" 2>/dev/null
echo "Drew site/public/social-card.png"
