#!/bin/sh
# Builds dist/Shoooot.app. Needs only the Command Line Tools.
# Set SIGN_IDENTITY to sign with a certificate instead of ad-hoc.
set -eu
cd "$(dirname "$0")/.."
root=$(cd .. && pwd)
# Put together away from the project: macOS keeps adding its own notes to files in places like the
# Desktop, and signing refuses to go over them.
work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
app="$work/Shoooot.app"

# One app for Apple silicon and Intel. Paths on this computer are left out of it.
[ -f Far/libshoooot_far.a ] || { echo "Build the bridge first: run 'make far' in $root."; exit 1; }
binaries=
for cpu in arm64 x86_64; do
  swift build -c release --product Shoooot --triple "$cpu-apple-macosx14.0" --scratch-path ".build/$cpu" \
    -Xswiftc -file-prefix-map -Xswiftc "$root=." -Xswiftc -gnone
  binaries="$binaries $(swift build -c release --triple "$cpu-apple-macosx14.0" --scratch-path ".build/$cpu" --show-bin-path)/Shoooot"
done

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# shellcheck disable=SC2086 -- two paths, neither with spaces in the part we control
lipo -create $binaries -output "$app/Contents/MacOS/Shoooot"
strip -rSTx "$app/Contents/MacOS/Shoooot"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/Shoooot.icns "$app/Contents/Resources/"
# What phones see when they scan the code: the setup page and the phone app.
apk="$root/android/app/build/outputs/apk/release/app-release.apk"
[ -f "$apk" ] || { echo "Build the phone app first: run 'make' in $root."; exit 1; }
cp "$root/NOTICE" "$root/far/THIRD-PARTY.txt" "$app/Contents/Resources/"
mkdir "$app/Contents/Resources/web"
cp "$root"/docs/app/* "$app/Contents/Resources/web/"
cp "$apk" "$app/Contents/Resources/web/shoooot.apk"
# Where to meet when the two aren't on the same Wi-Fi, if relay/deploy.sh has set that up.
relay=$(cat "$root/.relay-url" 2>/dev/null || true)
[ -z "$relay" ] || plutil -replace ShooootRelay -string "$relay" "$app/Contents/Info.plist"

xattr -cr "$app"
codesign --force --options runtime --entitlements Resources/Shoooot.entitlements --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --deep --strict "$app"

mkdir -p "$root/dist"
rm -rf "${root:?}/dist/Shoooot.app" "${root:?}/dist/Shoooot.zip"
# The zip is what people download.
ditto -c -k --norsrc --noextattr --keepParent "$app" "$root/dist/Shoooot.zip"
ditto --norsrc --noextattr "$app" "$root/dist/Shoooot.app"
echo "Built $root/dist/Shoooot.app${relay:+, using $relay}"
