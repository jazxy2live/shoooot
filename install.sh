#!/bin/sh
# Installs Shoooot on a Mac, or updates it. The phone app comes with it.
# https://github.com/jazxy2live/shoooot
set -eu

fail() { printf '%s\n' "$*" >&2; exit 1; }

# In a function, so that nothing runs if this script arrives only halfway.
main() {
  [ "$(uname -s)" = Darwin ] || fail "Run this on your Mac. The phone app installs from there."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "Shoooot needs macOS 14 or later."

  work=$(mktemp -d)
  trap 'rm -rf "${work:?}"' EXIT

  echo "Downloading Shoooot..."
  curl -fsSL --retry 3 -o "$work/Shoooot.zip" \
    "https://github.com/jazxy2live/shoooot/releases/latest/download/Shoooot.zip" ||
    fail "Couldn't download it. Check your connection and try again."
  ditto -x -k "$work/Shoooot.zip" "$work"
  codesign --verify --deep --strict "$work/Shoooot.app" 2>/dev/null ||
    fail "The download is damaged. Please try again."

  apps=/Applications
  if [ ! -w "$apps" ]; then
    apps="$HOME/Applications"
    mkdir -p "$apps"
  fi
  if pkill -x Shoooot; then sleep 1; fi
  rm -rf "${apps:?}/Shoooot.app"
  ditto "$work/Shoooot.app" "$apps/Shoooot.app"
  open "$apps/Shoooot.app"

  echo "Installed in $apps. Now scan the code on your screen with your phone."
  echo "Already paired? It's in the menu bar: right-click the star."
}

main
