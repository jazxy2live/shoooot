#!/bin/sh
# Puts the relay online in your Cloudflare account. The free plan is enough.
set -eu
cd "$(dirname "$0")"
export WRANGLER_HIDE_BANNER=true
# Wrangler needs a recent Node, so use the one installed next to it.
[ -d node_modules ] || npm ci
PATH="$PWD/node_modules/.bin:$PATH"

wrangler whoami 2>&1 | grep -qi "not authenticated" && wrangler login
./scripts/prepare.sh
[ -f public/shoooot.apk ] || { echo "Build the phone app first: run 'make phone' in the folder above."; exit 1; }

log=$(mktemp)
trap 'rm -f "$log"' EXIT
wrangler deploy | tee "$log"
url=$(grep -Eo 'https://[A-Za-z0-9.-]+\.workers\.dev' "$log" | head -1 || true)
[ -n "$url" ] || { echo "Couldn't find the relay's address in the output above. Put it in .relay-url by hand."; exit 1; }
printf '%s\n' "$url" > ../.relay-url
echo "Your relay is at $url"
