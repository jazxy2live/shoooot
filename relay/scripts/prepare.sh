#!/bin/sh
# Gathers what the relay serves to browsers: the setup page, and the phone app if it's built.
set -eu
cd "$(dirname "$0")/.."
rm -rf public && mkdir public
cp ../docs/app/* public/
apk=../android/app/build/outputs/apk/release/app-release.apk
if [ -f "$apk" ]; then cp "$apk" public/shoooot.apk; fi
printf '/shoooot.apk\n  Content-Type: application/vnd.android.package-archive\n/*\n  Referrer-Policy: no-referrer\n  X-Content-Type-Options: nosniff\n' > public/_headers
