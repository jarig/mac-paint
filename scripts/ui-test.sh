#!/bin/bash
# Launches the real app and runs the scripted end-to-end UI check (see Sources/MacPaint/UITestRunner.swift).
# Note: uses the general pasteboard during the run and restores its previous contents afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$(scripts/build-app.sh | tail -1)"
OUT="${1:-build/ui-test}"
rm -rf "$OUT" && mkdir -p "$OUT"
"$APP/Contents/MacOS/MacPaint" --ui-test "$(cd "$OUT" && pwd)" -ApplePersistenceIgnoreState YES
