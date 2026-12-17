#!/bin/sh
# Runs the Mac tests. Set SHOOOOT_TEST_RELAY=http://127.0.0.1:8787 to include the relay ones.
set -eu
cd "$(dirname "$0")/.."
# Without Xcode, SwiftPM doesn't always find the testing macros by itself.
plugins=$(xcode-select -p)/usr/lib/swift/host/plugins/testing
if [ -d "$plugins" ]; then set -- -Xswiftc -plugin-path -Xswiftc "$plugins" "$@"; fi
exec swift test "$@"
