#!/bin/sh
# Redraws the Mac icon and the Android drawables after Mark.swift changes.
set -eu
cd "$(dirname "$0")/.."
tool=$(mktemp -d)
trap 'rm -rf "$tool"' EXIT
swiftc -o "$tool/make-logo" scripts/make-logo/main.swift Sources/ShooootCore/Mark.swift
"$tool/make-logo" "$(cd .. && pwd)"
