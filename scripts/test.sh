#!/bin/bash
# Runs the PaintCore model tests (Swift Testing). Works with Xcode or with Command Line Tools only.
set -euo pipefail
cd "$(dirname "$0")/.."
DEV="$(xcode-select -p)"
ARGS=()
if [[ "$DEV" == *CommandLineTools* ]]; then
  F="$DEV/Library/Developer/Frameworks"
  L="$DEV/Library/Developer/usr/lib"
  ARGS=(-Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L")
fi
swift test "${ARGS[@]}" "$@"
